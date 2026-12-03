#include <stdint.h>
#include <stddef.h>

#define RTLD_NEXT ((void *)-1L)
#define DBUS_MESSAGE_TYPE_METHOD_RETURN 2
#define DBUS_MESSAGE_TYPE_ERROR 3
#define DBUS_TYPE_STRING ((int)'s')

extern void *dlsym(void *handle, const char *symbol);
extern int strcmp(const char *s1, const char *s2);

extern int dbus_message_get_type(void *message);
extern const char *dbus_message_get_error_name(void *message);
extern uint32_t dbus_message_get_reply_serial(void *message);
extern void *dbus_message_new(int message_type);
extern int dbus_message_set_reply_serial(void *message, uint32_t reply_serial);
extern int dbus_message_set_sender(void *message, const char *sender);
extern int dbus_message_append_args(void *message, int first_arg_type, ...);
extern void dbus_message_unref(void *message);

static void *(*real_steal_reply)(void *pending) = NULL;

void *dbus_pending_call_steal_reply(void *pending) {
    if (!real_steal_reply) {
        real_steal_reply = (void *(*)(void *))dlsym(RTLD_NEXT, "dbus_pending_call_steal_reply");
    }
    void *msg = real_steal_reply ? real_steal_reply(pending) : NULL;
    if (msg && dbus_message_get_type(msg) == DBUS_MESSAGE_TYPE_ERROR) {
        const char *err = dbus_message_get_error_name(msg);
        if (err && strcmp(err, "org.freedesktop.DBus.Error.AppArmorSecurityContextUnknown") == 0) {
            uint32_t serial = dbus_message_get_reply_serial(msg);
            void *ret = dbus_message_new(DBUS_MESSAGE_TYPE_METHOD_RETURN);
            if (ret) {
                const char *val = "unconfined";
                dbus_message_set_reply_serial(ret, serial);
                dbus_message_set_sender(ret, "org.freedesktop.DBus");
                dbus_message_append_args(ret, DBUS_TYPE_STRING, &val, 0);
                dbus_message_unref(msg);
                return ret;
            }
        }
    }
    return msg;
}
