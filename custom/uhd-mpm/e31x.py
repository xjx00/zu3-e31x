#
# Copyright 2018-2019 Ettus Research, a National Instruments Company
# Copyright 2019 Ettus Research, a National Instruments Brand
#
# SPDX-License-Identifier: GPL-3.0-or-later
#
"""
ThunderZU adaptation of E310 implementation module
"""

import copy
import re
from pathlib import Path

from usrp_mpm.components import ZynqComponents
from usrp_mpm.dboard_manager import E31x_db
from usrp_mpm.mpmutils import assert_compat_number
from usrp_mpm.periph_manager import PeriphManagerBase
from usrp_mpm.periph_manager.e31x_periphs import MboardRegsControl
from usrp_mpm.rpc_utils import no_claim, no_rpc
from usrp_mpm.sys_utils.udev import get_spidev_nodes
from usrp_mpm.xports import XportMgrUDP

E310_DEFAULT_CLOCK_SOURCE = "internal"
E310_DEFAULT_TIME_SOURCE = "internal"
E310_DEFAULT_ENABLE_FPGPIO = True
E310_DEFAULT_DONT_RELOAD_FPGA = True  # ThunderZU static FPGA
E310_FPGA_COMPAT = (6, 0)
E310_DBOARD_SLOT_IDX = 0
E310_GPIO_SRC_PS = "PS"
E310_GPIO_SRC_USER_APP = "USER_APP"
# We use the index positions of RFA and RFB to map between name and radio index
E310_GPIO_SRCS = ("RFA", "RFB", E310_GPIO_SRC_PS, E310_GPIO_SRC_USER_APP)
E310_FPGPIO_WIDTH = 6
E310_GPIO_BANKS = [
    "INT0",
]

###############################################################################
# Transport managers
###############################################################################
# pylint: disable=too-few-public-methods


class E310XportMgrUDP(XportMgrUDP):
    "E310-specific UDP configuration"

    def __init__(self, log, args, roles):
        self.iface_config = {
            roles["internal"]: {"label": "misc-enet-int-regs", "type": "internal"},
            roles["forward"]: {"label": "", "type": "forward"},
        }
        super().__init__(log, args)


# pylint: enable=too-few-public-methods


###############################################################################
# Main Class
###############################################################################
# We need to disable the no-self-use check, because we might require self to
# become an RPC method, but PyLint doesnt' know that.
# pylint: disable=no-self-use
class e31x(ZynqComponents, PeriphManagerBase):
    """
    Holds E310 specific attributes and methods
    """

    #########################################################################
    # Overridables
    #
    # See PeriphManagerBase for documentation on these fields
    #########################################################################
    description = "ThunderZU ZU3-E310 (E310 compatibility mode)"
    # 0x77d2 and 0x77d3
    pids = {0x77D2: "e310_sg1", 0x77D3: "e310_sg3"}  # sg1  # sg3
    # Static identity: no physical EEPROM access.
    mboard_eeprom_addr = None
    mboard_eeprom_offset = 0
    mboard_eeprom_max_len = 64
    mboard_eeprom_path_index = 1
    mboard_info = {"type": "e3xx"}
    mboard_sensor_callback_map = {"ref_locked": "get_ref_lock_sensor"}
    # Static identity: no physical EEPROM access.
    dboard_eeprom_addr = None
    dboard_eeprom_path_index = 0
    # Actual DB EEPROM bytes are just 28. Reading just a couple more.
    # Refer e300_eeprom_manager.hpp
    dboard_eeprom_max_len = 32
    max_num_dboards = 1
    # ZynqMP PS SPI0, CS0.
    dboard_spimaster_addrs = ["ff040000.spi"]
    # E310-specific settings
    # Label for the mboard UIO
    mboard_regs_label = "mboard-regs"
    # Override the list of updateable components
    updateable_components = {}
    # Static FPGA: keep RPC methods across claim/unclaim.
    clear_rpc_registry_on_unclaim = False

    @classmethod
    def generate_device_info(cls, eeprom_md, mboard_info, dboard_infos):
        """Static board identity; no Mender/EEPROM dependency."""
        from usrp_mpm import __githash__, __version__
        mboard_info["mpm_sw_version"] = __version__ + ("-g" + __githash__ if __githash__ else "")
        mboard_info["product"] = cls.pids[eeprom_md["pid"]]
        for i, info in enumerate(dboard_infos):
            mboard_info[f"dboard_{i}_pid"] = str(info["pid"])
            mboard_info[f"dboard_{i}_serial"] = str(info["eeprom_md"]["serial"])
        return mboard_info

    @staticmethod
    def list_required_dt_overlays(device_info):
        return []

    ### End of overridables ###################################################


    ###########################################################################
    # Ctor and device initialization tasks
    ###########################################################################
    def __init__(self, args):
        """Initialize real, preloaded ThunderZU hardware; fail explicitly."""
        self._time_source = None
        self._gpsd = None
        self.dboards = []
        self.dboard = None
        self.mboard_regs_control = None
        self._xport_mgrs = {}
        self._initialization_status = ""
        self._device_initialized = False
        self.mb_temp_sensor_type = None
        self.mboard_info = {"type": "e3xx"}
        super(e31x, self).__init__()
        if self._initialization_status:
            raise RuntimeError(self._initialization_status)
        args = self._update_default_args(dict(args))
        args["no_reload_fpga"] = "true"
        self.args_cached = args
        self._do_not_reload_default = True
        self._do_not_reload = True
        try:
            self._init_normal()
        except Exception as ex:
            self._device_initialized = False
            self._initialization_status = str(ex)
            self.log.error("ThunderZU initialization failed: %s", ex)
            raise

    def _init_gps_sensors(self):
        self._gpsd = None

    def _init_normal(self):
        if self._device_initialized:
            return
        self.overlay_apply()
        self._check_uio_map("mboard-regs", 0x80020000)
        self._check_uio_map("misc-enet-int-regs", 0x80012000)
        # Check read-only compatibility before touching AD9361 or clock controls.
        self.mboard_regs_control = MboardRegsControl(self.mboard_regs_label, self.log)
        self._check_fpga_compat()
        self.log.info("ThunderZU FPGA compatibility passed")
        self.init_dboards(self.args_cached)
        self.dboard = self.dboards[E310_DBOARD_SLOT_IDX]
        # Base.init_dboards sets initialized=True before RF peripheral status is checked.
        self._device_initialized = False
        if not self.dboard._periphs_initialized:
            raise RuntimeError("AD9361 peripheral initialization failed; see E31x_db log")
        self._init_peripherals(self.args_cached)
        self._device_initialized = True
        self._initialization_status = "No errors."

    @no_rpc
    def _check_uio_map(self, label, expected_addr):
        from usrp_mpm.sys_utils.uio import find_uio_device
        path, info = find_uio_device(label, self.log)
        if not path or not Path(path).is_char_device():
            raise RuntimeError(f"Missing UIO device: {label}")
        if info.get("addr") != expected_addr or info.get("size", 0) < 0x2000:
            raise RuntimeError(f"Unexpected UIO mapping for {label}: {info}")
        self.log.info("UIO %s: %s, addr=0x%08x", label, path, expected_addr)

    @no_rpc
    def overlay_apply(self):
        state = self.fpga_manager.get_state()
        if state != "operating":
            raise RuntimeError(f"Preloaded FPGA not operating: {state}")
        self.log.info("Using preloaded FPGA and static device tree")

    def _init_dboards(self, dboard_infos, override_dboard_pids, default_args):
        if override_dboard_pids:
            raise NotImplementedError("ThunderZU has a fixed integrated AD9361")
        spi_nodes = [p for p in get_spidev_nodes(self.dboard_spimaster_addrs[0])
                     if p and p.endswith(".0") and Path(p).is_char_device()]
        if len(spi_nodes) != 1:
            raise RuntimeError(f"Expected one SPI0 CS0 device, got {spi_nodes}")
        self.log.info("AD9361 SPI: %s", spi_nodes[0])
        info = dict(dboard_infos[0], spi_nodes=spi_nodes, default_args=default_args)
        self.dboards.append(E31x_db(E310_DBOARD_SLOT_IDX, **info))

    def _check_fpga_compat(self):
        "Throw an exception if the compat numbers don't match up"
        actual_compat = self.mboard_regs_control.get_compat_number()
        self.log.debug(
            "Actual FPGA compat number: {:d}.{:d}".format(actual_compat[0], actual_compat[1])
        )
        assert_compat_number(
            E310_FPGA_COMPAT,
            self.mboard_regs_control.get_compat_number(),
            component="FPGA",
            fail_on_old_minor=True,
            log=self.log,
        )

    def _init_ref_clock_and_time(self, default_args):
        """
        Initialize clock and time sources. After this function returns, the
        reference signals going to the FPGA are valid.
        """
        self.set_clock_source(default_args.get("clock_source", E310_DEFAULT_CLOCK_SOURCE))
        self.set_time_source(default_args.get("time_source", E310_DEFAULT_TIME_SOURCE))

    def _init_peripherals(self, args):
        self.mboard_regs_control.get_git_hash()
        self.mboard_regs_control.get_build_timestamp()
        self._init_ref_clock_and_time(args)
        self._configure_transport(args)
        self.log.debug("mboard info: %s", self.mboard_info)

    @no_rpc
    def _configure_transport(self, args):
        # Identify by the actual DT-backed controller, not enumeration order.
        roles = {}
        for entry in Path("/sys/class/net").iterdir():
            device = entry / "device"
            if not device.exists():
                continue
            names = (device.resolve().name, (device / "of_node").resolve().name)
            for role, address in (("internal", "80000000"), ("forward", "ff0e0000")):
                if any(n in (address + ".ethernet", "ethernet@" + address) for n in names):
                    if role in roles:
                        raise RuntimeError(f"Multiple interfaces for {role}")
                    roles[role] = entry.name
        if len(roles) != 2:
            self.log.warning("CHDR interfaces incomplete: %s; hardware-only initialization", roles)
            self._xport_mgrs = {}
            return False
        self.log.info("CHDR interfaces: %s", roles)
        args = dict(args)
        args["bridge_mode"] = False
        self._xport_mgrs = {"udp": E310XportMgrUDP(self.log, args, roles=roles)}
        return True

    def _read_mboard_eeprom(self):
        serial_file = Path("/etc/thunderzu-serial")
        serial = serial_file.read_text().strip() if serial_file.is_file() else "TZU0001"
        if not re.fullmatch(r"[A-Za-z0-9_-]{1,7}", serial):
            raise RuntimeError("Invalid ThunderZU serial (1-7 ASCII characters)")
        self._eeprom_head = {"pid": 0x77D2, "serial": serial, "rev": 0,
                             "rev_compat": 0, "eeprom_version": 1}
        self.eeprom_rawdata = self._eeprom_rawdata = b""
        self.log.info("Using static ThunderZU motherboard identity")

    def _get_dboard_info(self):
        return [{"pid": 0x0110,
                 "eeprom_md": {"pid": 0x0110, "serial": "TZUDB01", "rev": 0,
                               "eeprom_version": 1}, "eeprom_rawdata": b""}]


    ###########################################################################
    # Session init and deinit
    ###########################################################################
    def claim(self):
        """
        Fully initializes a device when the rpc_server claim()
        gets called to revive the device from idle state to be used
        by an UHD application
        """
        super(e31x, self).claim()
        try:
            self._init_normal()
        except BaseException as ex:
            self.log.error("e31x claim() failed: %s", str(ex))

    def init(self, args):
        if not self._device_initialized:
            return False
        args = self._update_default_args(dict(args))
        args["no_reload_fpga"] = "true"
        self._do_not_reload = True
        args["bridge_mode"] = False
        if not self._xport_mgrs and not self._configure_transport(args):
            raise RuntimeError("CHDR requires both PL NIXGE and PS GEM3 interfaces")
        udp = self._xport_mgrs["udp"]
        # Fail rather than advertise a usable session without valid IP interfaces.
        if len(udp._init_interfaces(udp.iface_config.keys())) != 2:
            raise RuntimeError("CHDR interfaces must both be UP with IPv4 addresses")
        self.set_clock_source(args.get("clock_source", E310_DEFAULT_CLOCK_SOURCE))
        self.set_time_source(args.get("time_source", E310_DEFAULT_TIME_SOURCE))
        return super(e31x, self).init(args)

    def apply_idle_overlay(self):
        return None

    def remove_idle_overlay(self):
        return None

    def list_owned_overlays(self):
        return []


    def deinit(self):
        if self._device_initialized:
            super(e31x, self).deinit()

    def tear_down(self):
        self._device_initialized = False
        super(e31x, self).tear_down()
        self.dboards = []
        self.dboard = None
        self.mboard_regs_control = None
        self._xport_mgrs = {}

    def is_idle(self):
        return False

    ###########################################################################
    # Device info
    ###########################################################################
    @no_claim
    def get_device_info_dyn(self):
        """
        Append the device info with current IP addresses.
        """
        if not self._device_initialized:
            return {}
        device_info = {}
        device_info.update(
            {
                "fpga_version": "{}.{}".format(*self.mboard_regs_control.get_compat_number()),
                "fpga_version_hash": "{:x}.{}".format(*self.mboard_regs_control.get_git_hash()),
                "fpga": self.updateable_components.get("fpga", {}).get("type", ""),
            }
        )
        return device_info

    ###########################################################################
    # Clock/Time API
    ###########################################################################
    def get_clock_sources(self):
        "Lists all available clock sources."
        self.log.trace("Listing available clock sources...")
        return (E310_DEFAULT_CLOCK_SOURCE,)

    def get_clock_source(self):
        "Returns the currently selected clock source"
        return E310_DEFAULT_CLOCK_SOURCE

    def set_clock_source(self, *args):
        """
        Note: E310 only supports one clock source ('internal'), so no need to do
        an awful lot here.
        """
        clock_source = args[0]
        assert (
            clock_source in self.get_clock_sources()
        ), "Cannot set to invalid clock source: {}".format(clock_source)

    def get_time_sources(self):
        return ["internal"]

    def get_time_source(self):
        "Return the currently selected time source"
        return self._time_source

    def set_time_source(self, time_source):
        "Set a time source"
        assert (
            time_source in self.get_time_sources()
        ), "Cannot set to invalid time source: {}".format(time_source)
        if time_source == self.get_time_source():
            self.log.trace("Nothing to do -- time source already set.")
            return
        self._time_source = time_source
        self.mboard_regs_control.set_time_source(time_source)

    def get_sync_sources(self):
        """
        List sync sources.
        """
        return [
            {"time_source": time_source, "clock_source": E310_DEFAULT_CLOCK_SOURCE}
            for time_source in self.get_time_sources()
        ]

    ###########################################################################
    # GPIO API
    ###########################################################################
    def get_gpio_banks(self):
        """
        Returns a list of GPIO banks over which MPM has any control
        """
        return E310_GPIO_BANKS

    def get_gpio_srcs(self, bank):
        """
        Return a list of valid GPIO sources for a given bank
        """
        assert bank in self.get_gpio_banks(), "Invalid GPIO bank: {}".format(bank)
        return E310_GPIO_SRCS

    def get_gpio_src(self, bank):
        """
        Return the currently selected GPIO source for a given bank. The return
        value is a list of strings. The length of the vector is identical to
        the number of controllable GPIO pins on this bank.
        """
        assert bank in self.get_gpio_banks(), "Invalid GPIO bank: {}".format(bank)
        gpio_master_reg = self.mboard_regs_control.get_fp_gpio_master()
        gpio_user_mux_reg = self.mboard_regs_control.get_fp_gpio_user_mux()
        gpio_radio_src_reg = self.mboard_regs_control.get_fp_gpio_radio_src()

        def get_gpio_src_i(gpio_pin_index):
            """
            Return the current radio source given a pin index.
            """
            if gpio_master_reg & (1 << gpio_pin_index):
                if gpio_user_mux_reg & (1 << gpio_pin_index):
                    return E310_GPIO_SRC_USER_APP
                else:
                    return E310_GPIO_SRC_PS
            radio_src = (gpio_radio_src_reg >> (2 * gpio_pin_index)) & 0b11
            assert radio_src in (0, 1)
            return E310_GPIO_SRCS[radio_src]

        return [get_gpio_src_i(i) for i in range(E310_FPGPIO_WIDTH)]

    def set_gpio_src(self, bank, src):
        """
        Set the GPIO source for a given bank.
        """
        assert bank in self.get_gpio_banks(), "Invalid GPIO bank: {}".format(bank)
        assert len(src) == E310_FPGPIO_WIDTH, "Invalid number of GPIO sources!"
        gpio_master_reg = 0x00
        gpio_user_mux_reg = 0x00
        gpio_radio_src_reg = self.mboard_regs_control.get_fp_gpio_radio_src()
        for src_index, src_name in enumerate(src):
            if src_name not in self.get_gpio_srcs(bank):
                raise RuntimeError(
                    "Invalid GPIO source name `{}' at bit position {}!".format(src_name, src_index)
                )
            gpio_master_flag = src_name in (E310_GPIO_SRC_PS, E310_GPIO_SRC_USER_APP)
            gpio_master_reg |= gpio_master_flag << src_index
            if src_name == E310_GPIO_SRC_USER_APP:
                gpio_user_mux_reg |= 1 << src_index
            if gpio_master_flag:
                continue
            # If PS is not the master, we also need to update the radio source:
            radio_index = E310_GPIO_SRCS.index(src_name)
            gpio_radio_src_reg = gpio_radio_src_reg | (radio_index << (2 * src_index))
        self.log.trace(
            "Setting GPIO bank {} to source {}: master=0x{:02X} user_mux=0x{:02X} radio_src=0x{:04X}".format(
                bank, src, gpio_master_reg, gpio_user_mux_reg, gpio_radio_src_reg
            )
        )
        self.mboard_regs_control.set_fp_gpio_master(gpio_master_reg)
        self.mboard_regs_control.set_fp_gpio_user_mux(gpio_user_mux_reg)
        self.mboard_regs_control.set_fp_gpio_radio_src(gpio_radio_src_reg)

    ###########################################################################
    # Hardware peripheral controls
    ###########################################################################
    def set_channel_mode(self, channel_mode):
        "Set channel mode in FPGA and select which tx channel to use"
        self.mboard_regs_control.set_channel_mode(channel_mode)

    ###########################################################################
    # Sensors
    ###########################################################################
    def get_ref_lock_sensor(self):
        """
        Return main refclock lock status. In the FPGA, this is the reflck output
        of the ppsloop module.
        """
        self.log.trace("Querying ref lock status.")
        lock_status = bool(self.mboard_regs_control.get_refclk_lock())
        return {
            "name": "ref_locked",
            "type": "BOOLEAN",
            "unit": "locked" if lock_status else "unlocked",
            "value": str(lock_status).lower(),
        }




    ###########################################################################
    # EEPROMs
    ###########################################################################
    def get_mb_eeprom(self):
        """
        Return a dictionary with EEPROM contents.

        All key/value pairs are string -> string.

        We don't actually return the EEPROM contents, instead, we return the
        mboard info again. This filters the EEPROM contents to what we think
        the user wants to know/see.
        """
        return self.mboard_info

    def set_mb_eeprom(self, _eeprom_vals):
        """
        See PeriphManagerBase.set_mb_eeprom() for docs.
        """
        self.log.warn("Called set_mb_eeprom(), but not implemented!")

    def get_db_eeprom(self, dboard_idx):
        """
        See PeriphManagerBase.get_db_eeprom() for docs.
        """
        if dboard_idx != E310_DBOARD_SLOT_IDX:
            self.log.warn(
                "Trying to access invalid dboard index {}. "
                "Using the only dboard.".format(dboard_idx)
            )
        db_eeprom_data = copy.copy(self.dboard.device_info)
        return db_eeprom_data

    def set_db_eeprom(self, _dboard_idx, _eeprom_data):
        """
        See PeriphManagerBase.set_db_eeprom() for docs.
        """
        self.log.warn("Called set_db_eeprom(), but not implemented!")

    ###########################################################################
    # Component updating
    ###########################################################################
    # Note: Component updating functions defined by ZynqComponents
    @no_rpc
    def _update_fpga_type(self):
        # Image loading and update are managed outside MPM.
        return None

    #######################################################################
    # Timekeeper API
    #######################################################################
    def get_clocks(self):
        """
        Gets the RFNoC-related clocks present in the FPGA design
        """
        return [
            {
                "name": "radio_clk",
                "freq": str(self.dboard.get_master_clock_rate()),
                "mutable": "true",
            },
            {
                "name": "bus_clk",
                "freq": str(100e6),
            },
        ]
