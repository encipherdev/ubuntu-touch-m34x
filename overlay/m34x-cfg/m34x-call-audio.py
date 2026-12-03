#!/usr/bin/env python3
"""
Galaxy M34 5G (m34x) oFono Voice-Call Audio Router via Android Audio@6.0 HIDL HAL.

Bridges Ubuntu Touch oFono VoiceCallManager state to the 32-bit Samsung
audio.primary.s5e8825.so HAL running inside LXC (/dev/hwbinder).
"""
import ctypes
import struct
import subprocess
import dbus
import dbus.mainloop.glib
from gi.repository import GLib

CALL_STATES = {"active", "held", "dialing", "alerting", "incoming", "waiting"}
active_calls = set()
in_call_mode = False

c_void_p = ctypes.c_void_p
c_char_p = ctypes.c_char_p
c_int = ctypes.c_int
c_uint = ctypes.c_uint
c_uint32 = ctypes.c_uint32
c_size_t = ctypes.c_size_t
c_float = ctypes.c_float


class GBinderParent(ctypes.Structure):
    _fields_ = [("index", ctypes.c_uint32), ("offset", ctypes.c_uint32)]


ReaderBuf = ctypes.c_byte * 512
WriterBuf = ctypes.c_byte * 512

gb = ctypes.CDLL("libgbinder.so.1")
gb.gbinder_servicemanager_new.argtypes = [c_char_p]
gb.gbinder_servicemanager_new.restype = c_void_p
gb.gbinder_servicemanager_unref.argtypes = [c_void_p]
gb.gbinder_servicemanager_get_service_sync.argtypes = [c_void_p, c_char_p, ctypes.POINTER(c_int)]
gb.gbinder_servicemanager_get_service_sync.restype = c_void_p
gb.gbinder_client_new.argtypes = [c_void_p, c_char_p]
gb.gbinder_client_new.restype = c_void_p
gb.gbinder_client_unref.argtypes = [c_void_p]
gb.gbinder_client_new_request.argtypes = [c_void_p]
gb.gbinder_client_new_request.restype = c_void_p
gb.gbinder_client_transact_sync_reply.argtypes = [c_void_p, c_uint32, c_void_p, ctypes.POINTER(c_int)]
gb.gbinder_client_transact_sync_reply.restype = c_void_p
gb.gbinder_remote_reply_init_reader.argtypes = [c_void_p, c_void_p]
gb.gbinder_reader_read_int32.argtypes = [c_void_p, ctypes.POINTER(ctypes.c_int32)]
gb.gbinder_reader_read_int32.restype = ctypes.c_bool
gb.gbinder_reader_read_object.argtypes = [c_void_p, ctypes.c_bool]
gb.gbinder_reader_read_object.restype = c_void_p
gb.gbinder_remote_object_ref.argtypes = [c_void_p]
gb.gbinder_remote_object_ref.restype = c_void_p
gb.gbinder_remote_object_unref.argtypes = [c_void_p]
gb.gbinder_local_request_unref.argtypes = [c_void_p]
gb.gbinder_remote_reply_unref.argtypes = [c_void_p]
gb.gbinder_local_request_init_writer.argtypes = [c_void_p, c_void_p]
gb.gbinder_local_request_append_int32.argtypes = [c_void_p, ctypes.c_int32]
gb.gbinder_local_request_append_float.argtypes = [c_void_p, c_float]
gb.gbinder_writer_append_int32.argtypes = [c_void_p, ctypes.c_int32]
gb.gbinder_writer_append_buffer_object.argtypes = [c_void_p, c_void_p, c_size_t]
gb.gbinder_writer_append_buffer_object.restype = c_uint
gb.gbinder_writer_append_buffer_object_with_parent.argtypes = [
    c_void_p, c_void_p, c_size_t, ctypes.POINTER(GBinderParent)
]
gb.gbinder_writer_append_buffer_object_with_parent.restype = c_uint

hal_state = {
    "sm": None,
    "primary_obj": None,
    "out_obj": None,
    "dc": None,
    "pc": None,
    "sc": None,
    "io_handle": 0,
}


def pactl_suspend(suspend: bool):
    val = "1" if suspend else "0"
    cmd = (
        f"XDG_RUNTIME_DIR=/run/user/32011 pactl suspend-sink sink.primary {val}; "
        f"XDG_RUNTIME_DIR=/run/user/32011 pactl suspend-source source.primary {val}"
    )
    subprocess.run(["su", "-", "phablet", "-c", cmd], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def set_stream_device(sc, device_id: int) -> int:
    st = c_int(0)
    empty_str = ctypes.create_string_buffer(b"")
    rq = gb.gbinder_client_new_request(sc)
    w = WriterBuf()
    gb.gbinder_local_request_init_writer(rq, ctypes.byref(w))
    vec_buf = (ctypes.c_byte * 16)()
    struct.pack_into("<II", vec_buf, 8, 1, 0)
    vec_idx = gb.gbinder_writer_append_buffer_object(ctypes.byref(w), ctypes.byref(vec_buf), 16)
    da_buf = (ctypes.c_byte * 48)()
    struct.pack_into("<I", da_buf, 0, device_id)
    p_vec = GBinderParent(vec_idx, 0)
    da_idx = gb.gbinder_writer_append_buffer_object_with_parent(
        ctypes.byref(w), ctypes.byref(da_buf), 48, ctypes.byref(p_vec)
    )
    p_da1 = GBinderParent(da_idx, 16)
    p_da2 = GBinderParent(da_idx, 32)
    gb.gbinder_writer_append_buffer_object_with_parent(ctypes.byref(w), empty_str, 1, ctypes.byref(p_da1))
    gb.gbinder_writer_append_buffer_object_with_parent(ctypes.byref(w), empty_str, 1, ctypes.byref(p_da2))
    rep = gb.gbinder_client_transact_sync_reply(sc, 18, rq, ctypes.byref(st))
    gb.gbinder_local_request_unref(rq)
    if rep:
        gb.gbinder_remote_reply_unref(rep)
    return st.value


def close_hal():
    st = c_int(0)
    sc = hal_state.get("sc")
    pc = hal_state.get("pc")
    dc = hal_state.get("dc")
    out_obj = hal_state.get("out_obj")
    primary_obj = hal_state.get("primary_obj")
    sm = hal_state.get("sm")

    if sc:
        r_cl = gb.gbinder_client_new_request(sc)
        rep_cl = gb.gbinder_client_transact_sync_reply(sc, 23, r_cl, ctypes.byref(st))
        gb.gbinder_local_request_unref(r_cl)
        if rep_cl:
            gb.gbinder_remote_reply_unref(rep_cl)
        gb.gbinder_client_unref(sc)
    if pc:
        gb.gbinder_client_unref(pc)
    if dc:
        gb.gbinder_client_unref(dc)
    if out_obj:
        gb.gbinder_remote_object_unref(out_obj)
    if primary_obj:
        gb.gbinder_remote_object_unref(primary_obj)
    if sm:
        gb.gbinder_servicemanager_unref(sm)

    for k in ("sm", "primary_obj", "out_obj", "dc", "pc", "sc"):
        hal_state[k] = None


def ensure_hal_open() -> bool:
    if hal_state["sc"] and hal_state["pc"]:
        return True

    close_hal()
    sm = gb.gbinder_servicemanager_new(b"/dev/hwbinder")
    st = c_int(0)
    factory = gb.gbinder_servicemanager_get_service_sync(
        sm, b"android.hardware.audio@6.0::IDevicesFactory/default", ctypes.byref(st)
    )
    if not factory:
        print("ERROR: IDevicesFactory/default not available", flush=True)
        gb.gbinder_servicemanager_unref(sm)
        return False

    fc = gb.gbinder_client_new(factory, b"android.hardware.audio@6.0::IDevicesFactory")
    req = gb.gbinder_client_new_request(fc)
    rep = gb.gbinder_client_transact_sync_reply(fc, 2, req, ctypes.byref(st))
    gb.gbinder_local_request_unref(req)
    gb.gbinder_client_unref(fc)
    if not rep:
        print("ERROR: openPrimaryDevice failed", flush=True)
        gb.gbinder_servicemanager_unref(sm)
        return False

    rd = ReaderBuf()
    gb.gbinder_remote_reply_init_reader(rep, ctypes.byref(rd))
    hs, rv = ctypes.c_int32(-1), ctypes.c_int32(-1)
    gb.gbinder_reader_read_int32(ctypes.byref(rd), ctypes.byref(hs))
    gb.gbinder_reader_read_int32(ctypes.byref(rd), ctypes.byref(rv))
    primary_obj = gb.gbinder_reader_read_object(ctypes.byref(rd), True)
    if primary_obj:
        gb.gbinder_remote_object_ref(primary_obj)
    gb.gbinder_remote_reply_unref(rep)
    if not primary_obj:
        print("ERROR: null primary_obj", flush=True)
        gb.gbinder_servicemanager_unref(sm)
        return False

    dc = gb.gbinder_client_new(primary_obj, b"android.hardware.audio@6.0::IDevice")
    pc = gb.gbinder_client_new(primary_obj, b"android.hardware.audio@6.0::IPrimaryDevice")

    hal_state["io_handle"] += 1
    r_out = gb.gbinder_client_new_request(dc)
    w = WriterBuf()
    gb.gbinder_local_request_init_writer(r_out, ctypes.byref(w))
    gb.gbinder_writer_append_int32(ctypes.byref(w), hal_state["io_handle"])
    dev_buf = (ctypes.c_byte * 48)()
    struct.pack_into("<I", dev_buf, 0, 1)
    dev_idx = gb.gbinder_writer_append_buffer_object(ctypes.byref(w), ctypes.byref(dev_buf), 48)
    empty_str = ctypes.create_string_buffer(b"")
    p1 = GBinderParent(dev_idx, 16)
    p2 = GBinderParent(dev_idx, 32)
    gb.gbinder_writer_append_buffer_object_with_parent(ctypes.byref(w), empty_str, 1, ctypes.byref(p1))
    gb.gbinder_writer_append_buffer_object_with_parent(ctypes.byref(w), empty_str, 1, ctypes.byref(p2))
    cfg_buf = (ctypes.c_byte * 88)()
    struct.pack_into("<IIi", cfg_buf, 0, 48000, 3, 1)
    gb.gbinder_writer_append_buffer_object(ctypes.byref(w), ctypes.byref(cfg_buf), 88)
    gb.gbinder_writer_append_int32(ctypes.byref(w), 2)
    sm_buf = (ctypes.c_byte * 16)()
    sm_idx = gb.gbinder_writer_append_buffer_object(ctypes.byref(w), ctypes.byref(sm_buf), 16)
    p_sm = GBinderParent(sm_idx, 0)
    gb.gbinder_writer_append_buffer_object_with_parent(ctypes.byref(w), empty_str, 0, ctypes.byref(p_sm))

    rep_out = gb.gbinder_client_transact_sync_reply(dc, 9, r_out, ctypes.byref(st))
    gb.gbinder_local_request_unref(r_out)
    out_obj = None
    if rep_out:
        rr = ReaderBuf()
        gb.gbinder_remote_reply_init_reader(rep_out, ctypes.byref(rr))
        gb.gbinder_reader_read_int32(ctypes.byref(rr), ctypes.byref(hs))
        gb.gbinder_reader_read_int32(ctypes.byref(rr), ctypes.byref(rv))
        out_obj = gb.gbinder_reader_read_object(ctypes.byref(rr), True)
        if out_obj:
            gb.gbinder_remote_object_ref(out_obj)
        gb.gbinder_remote_reply_unref(rep_out)

    if not out_obj:
        print(f"ERROR: openOutputStream failed st={st.value} hs={hs.value} rv={rv.value}", flush=True)
        gb.gbinder_client_unref(dc)
        gb.gbinder_client_unref(pc)
        gb.gbinder_remote_object_unref(primary_obj)
        gb.gbinder_servicemanager_unref(sm)
        return False

    sc = gb.gbinder_client_new(out_obj, b"android.hardware.audio@6.0::IStream")
    hal_state.update({
        "sm": sm,
        "primary_obj": primary_obj,
        "out_obj": out_obj,
        "dc": dc,
        "pc": pc,
        "sc": sc,
    })
    return True


def activate_call_route() -> bool:
    st = c_int(0)
    pc = hal_state["pc"]
    sc = hal_state["sc"]

    r_mode = gb.gbinder_client_new_request(pc)
    gb.gbinder_local_request_append_int32(r_mode, 2)
    rep_m = gb.gbinder_client_transact_sync_reply(pc, 27, r_mode, ctypes.byref(st))
    gb.gbinder_local_request_unref(r_mode)
    if rep_m:
        gb.gbinder_remote_reply_unref(rep_m)
    if st.value != 0:
        return False

    rc_dev = set_stream_device(sc, 1)
    if rc_dev != 0:
        return False

    r_vol = gb.gbinder_client_new_request(pc)
    gb.gbinder_local_request_append_float(r_vol, 1.0)
    rep_v = gb.gbinder_client_transact_sync_reply(pc, 26, r_vol, ctypes.byref(st))
    gb.gbinder_local_request_unref(r_vol)
    if rep_v:
        gb.gbinder_remote_reply_unref(rep_v)
    return st.value == 0


def enter_cpcall():
    global in_call_mode
    if in_call_mode:
        return
    in_call_mode = True
    print("Entering HIDL cpcall audio mode", flush=True)
    pactl_suspend(True)
    for name, val in (
        ("SPK Active", 0),
        ("SPEAKER Switch", 0),
        ("ABOX UAIF1 SPK", "RESERVED"),
    ):
        subprocess.run(
            ["amixer", "-c", "0", "cset", f"name={name}", str(val)],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )

    try:
        if not ensure_hal_open():
            return
        if not activate_call_route():
            print("Retrying HIDL cpcall after reopening HAL", flush=True)
            close_hal()
            if not ensure_hal_open() or not activate_call_route():
                print("ERROR: failed to activate HIDL cpcall route", flush=True)
                return
        print("HIDL cpcall active", flush=True)
    except Exception as e:
        print(f"enter_cpcall exception: {e}", flush=True)


def exit_cpcall():
    global in_call_mode
    if not in_call_mode:
        return
    in_call_mode = False
    print("Exiting HIDL cpcall audio mode", flush=True)
    st = c_int(0)
    try:
        sc = hal_state.get("sc")
        pc = hal_state.get("pc")
        if sc:
            set_stream_device(sc, 2)
        if pc:
            r_mode = gb.gbinder_client_new_request(pc)
            gb.gbinder_local_request_append_int32(r_mode, 0)
            rep_m = gb.gbinder_client_transact_sync_reply(pc, 27, r_mode, ctypes.byref(st))
            gb.gbinder_local_request_unref(r_mode)
            if rep_m:
                gb.gbinder_remote_reply_unref(rep_m)
        if sc:
            r_sb = gb.gbinder_client_new_request(sc)
            rep_sb = gb.gbinder_client_transact_sync_reply(sc, 13, r_sb, ctypes.byref(st))
            gb.gbinder_local_request_unref(r_sb)
            if rep_sb:
                gb.gbinder_remote_reply_unref(rep_sb)
    except Exception as e:
        print(f"exit_cpcall exception: {e}", flush=True)
        close_hal()

    subprocess.run(["/etc/systemd/system/m34x-cfg/init-abox-alsa.sh"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    pactl_suspend(False)


def update_audio():
    if active_calls:
        enter_cpcall()
    else:
        exit_cpcall()


def on_call_added(call_path, props):
    state = str(props.get("State", ""))
    if state in CALL_STATES or not state:
        active_calls.add(str(call_path))
        update_audio()


def on_call_removed(call_path):
    active_calls.discard(str(call_path))
    update_audio()


def check_existing_calls(bus):
    try:
        mgr = bus.get_object("org.ofono", "/ril_0")
        vcm = dbus.Interface(mgr, "org.ofono.VoiceCallManager")
        for call_path, props in vcm.GetCalls():
            on_call_added(call_path, props)
    except Exception:
        pass


def sync_smsc(bus):
    synced = False
    for path in ("/ril_0", "/ril_1"):
        try:
            obj = bus.get_object("org.ofono", path)
            mm = dbus.Interface(obj, "org.ofono.MessageManager")
            props = mm.GetProperties()
            sca = str(props.get("ServiceCenterAddress", ""))
            if sca:
                mm.SetProperty("ServiceCenterAddress", dbus.String(sca))
                print(f"sync_smsc {path}: {sca}", flush=True)
                synced = True
        except Exception:
            pass
    return not synced  # keep retrying via GLib.timeout_add_seconds until synced


def on_modem_prop_changed(name, value, path=None):
    if name in ("Online", "Interfaces", "Powered"):
        bus = dbus.SystemBus()
        GLib.timeout_add_seconds(2, sync_smsc, bus)


def main():
    dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
    bus = dbus.SystemBus()
    bus.add_signal_receiver(
        on_call_added,
        signal_name="CallAdded",
        dbus_interface="org.ofono.VoiceCallManager",
    )
    bus.add_signal_receiver(
        on_call_removed,
        signal_name="CallRemoved",
        dbus_interface="org.ofono.VoiceCallManager",
    )
    bus.add_signal_receiver(
        on_modem_prop_changed,
        signal_name="PropertyChanged",
        dbus_interface="org.ofono.Modem",
        path_keyword="path",
    )
    check_existing_calls(bus)
    if sync_smsc(bus):
        GLib.timeout_add_seconds(5, sync_smsc, bus)
    GLib.MainLoop().run()


if __name__ == "__main__":
    main()
