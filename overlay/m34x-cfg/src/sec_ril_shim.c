#include <stddef.h>
#include <stdint.h>

extern void *dlopen(const char *filename, int flags);
extern void *dlsym(void *handle, const char *symbol);
extern char *dlerror(void);
extern int __android_log_print(int prio, const char *tag, const char *fmt, ...);
extern int pthread_mutex_lock(void *mutex);
extern int pthread_mutex_unlock(void *mutex);
extern size_t strlen(const char *s);
extern int strcmp(const char *a, const char *b);
extern void *memcpy(void *dst, const void *src, size_t n);

#define RTLD_NOW 2
#define LOG_INFO 4
#define LOG_ERR  6
#define RIL_REQUEST_GET_SMSC_ADDRESS 100
#define TAG "sec-ril-smsc-shim"

typedef void (*RIL_RequestFunc)(int request, void *data, size_t datalen, void *t, int socket_id);
typedef void (*RIL_OnRequestComplete)(void *t, int e, void *response, size_t responselen);

struct RIL_Env {
    RIL_OnRequestComplete OnRequestComplete;
    void (*OnUnsolicitedResponse)(int unsolResponse, const void *data, size_t datalen, int socket_id);
    void (*RequestTimedCallback)(void (*callback)(void *param), void *param, const void *relativeTime);
    void (*OnRequestAck)(void *t);
};

/* Samsung RIL_RadioFunctions has dual-slot layout: slot0 at +0, slot1 at +56 */
struct RIL_RadioFunctions_Slot {
    int version;
    int pad;
    RIL_RequestFunc onRequest;
    void *onStateRequest;
    void *supports;
    void *onCancel;
    void *getVersion;
    void *pad_extra;
};

static const struct RIL_Env *g_real_env = NULL;
static struct RIL_Env g_wrap_env;
static RIL_RequestFunc g_real_onRequest0 = NULL;
static RIL_RequestFunc g_real_onRequest1 = NULL;

/* Simple fixed-size ring buffer for GET_SMSC_ADDRESS tokens */
#define MAX_TOKENS 64
static void *g_smsc_tokens[MAX_TOKENS];
static int g_tok_idx = 0;
static uint64_t g_lock[8] = {0};

static void record_smsc_token(void *t) {
    pthread_mutex_lock(g_lock);
    g_smsc_tokens[g_tok_idx] = t;
    g_tok_idx = (g_tok_idx + 1) % MAX_TOKENS;
    pthread_mutex_unlock(g_lock);
}

static int consume_smsc_token(void *t) {
    int found = 0;
    pthread_mutex_lock(g_lock);
    for (int i = 0; i < MAX_TOKENS; i++) {
        if (g_smsc_tokens[i] == t) {
            g_smsc_tokens[i] = NULL;
            found = 1;
            break;
        }
    }
    pthread_mutex_unlock(g_lock);
    return found;
}

typedef void (*SetEnableUnsol_fn)(void *sec_ril, int enable);
typedef void *(*GetSoundMgr_fn)(void *sec_ril);
typedef void *(*CreateMsg_fn)(void *handler, int what, void *obj);
typedef int (*MpInt_fn)(void *mp, void *msg, int a);
typedef int (*MpInt2_fn)(void *mp, void *msg, int a, int b);

static SetEnableUnsol_fn g_set_enable_unsol = NULL;
static GetSoundMgr_fn g_get_sound_mgr = NULL;
static CreateMsg_fn g_create_msg = NULL;
static MpInt_fn g_mp_set_clock = NULL;
static MpInt_fn g_mp_set_mute = NULL;
static MpInt2_fn g_mp_set_mode = NULL;
static MpInt2_fn g_mp_set_path = NULL;
static MpInt2_fn g_mp_set_vol = NULL;
static uintptr_t g_impl_base = 0;

static void *get_sec_ril(int sock) {
    if (!g_impl_base || sock < 0 || sock > 1) return NULL;
    void ***arr_ptr = (void ***)(g_impl_base + 0x4df068);
    void **proxy_arr = *arr_ptr;
    if (!proxy_arr) return NULL;
    void *proxy = proxy_arr[sock];
    if (!proxy) return NULL;
    return *(void **)((uint8_t *)proxy + 0x8);
}

static void setup_cp_call_audio(int sock, int enable) {
    void *sec_ril = get_sec_ril(sock);
    if (!sec_ril || !g_get_sound_mgr || !g_create_msg) return;
    void *snd_mgr = g_get_sound_mgr(sec_ril);
    if (!snd_mgr) return;
    void *mp = *(void **)((uint8_t *)snd_mgr + 0x20);
    if (!mp) return;
    if (enable) {
        int r1 = g_mp_set_clock ? g_mp_set_clock(mp, g_create_msg(snd_mgr, 105, NULL), 1) : -99;
        int r2 = g_mp_set_mode  ? g_mp_set_mode(mp, g_create_msg(snd_mgr, 105, NULL), 2, 0) : -99;
        int r3 = g_mp_set_path  ? g_mp_set_path(mp, g_create_msg(snd_mgr, 105, NULL), 0, 0) : -99;
        int r4 = g_mp_set_vol   ? g_mp_set_vol(mp, g_create_msg(snd_mgr, 105, NULL), 0, 5) : -99;
        int r5 = g_mp_set_mute  ? g_mp_set_mute(mp, g_create_msg(snd_mgr, 105, NULL), 0) : -99;
        __android_log_print(LOG_ERR, TAG, "CP call audio ENABLED sock=%d rc=(%d,%d,%d,%d,%d)", sock, r1, r2, r3, r4, r5);
    } else {
        int r2 = g_mp_set_mode  ? g_mp_set_mode(mp, g_create_msg(snd_mgr, 105, NULL), 0, 0) : -99;
        int r1 = g_mp_set_clock ? g_mp_set_clock(mp, g_create_msg(snd_mgr, 105, NULL), 0) : -99;
        __android_log_print(LOG_ERR, TAG, "CP call audio DISABLED sock=%d rc=(%d,%d)", sock, r1, r2);
    }
}

static void ensure_unsol_enabled(int sock) {
    if (!g_set_enable_unsol) return;
    void *sec_ril = get_sec_ril(sock);
    if (!sec_ril) return;
    uint8_t *flag = (uint8_t *)sec_ril + 0x101;
    if (*flag == 0) {
        __android_log_print(LOG_INFO, TAG, "Enabling UnsolResponse for sock=%d (was 0)", sock);
        g_set_enable_unsol(sec_ril, 1);
    }
}

static void wrap_onRequest(RIL_RequestFunc real_fn, int request, void *data, size_t datalen, void *t, int socket_id) {
    ensure_unsol_enabled(socket_id);
    if (request == RIL_REQUEST_GET_SMSC_ADDRESS) {
        record_smsc_token(t);
    } else if (request == 10 || request == 40 || request == 53) {
        setup_cp_call_audio(socket_id, 1);
    } else if (request == 12 || request == 13 || request == 14) {
        setup_cp_call_audio(socket_id, 0);
    }
    real_fn(request, data, datalen, t, socket_id);
}

static void wrap_onRequest0(int req, void *data, size_t len, void *t, int sock) {
    wrap_onRequest(g_real_onRequest0, req, data, len, t, sock);
}

static void wrap_onRequest1(int req, void *data, size_t len, void *t, int sock) {
    wrap_onRequest(g_real_onRequest1, req, data, len, t, sock);
}

static void wrap_OnRequestComplete(void *t, int e, void *response, size_t responselen) {
    if (e == 0 && response != NULL && consume_smsc_token(t)) {
        const char *orig = (const char *)response;
        static char fixed[64];
        size_t len = strlen(orig);
        if (len > 0 && len < sizeof(fixed) - 2) {
            /* Convert "\"905598008000\",145" -> "+905598008000" (or strip quotes/,toa) */
            const char *p = orig;
            int is_intl = 0;
            for (size_t i = 0; i + 3 < len; i++) {
                if (orig[i] == ',' && orig[i+1] == '1' && orig[i+2] == '4' && orig[i+3] == '5') {
                    is_intl = 1;
                }
            }
            if (*p == '"') p++;
            size_t out_i = 0;
            if (is_intl && *p != '+') fixed[out_i++] = '+';
            while (*p && *p != '"' && *p != ',' && out_i < sizeof(fixed) - 1) {
                fixed[out_i++] = *p++;
            }
            fixed[out_i] = '\0';
            __android_log_print(LOG_INFO, TAG, "GET_SMSC_ADDRESS intercepted. Original: %s -> Fixed: %s", orig, fixed);
            g_real_env->OnRequestComplete(t, e, fixed, out_i + 1);
            return;
        }
    }
    g_real_env->OnRequestComplete(t, e, response, responselen);
}

static void wrap_OnUnsolicitedResponse(int unsolResponse, const void *data, size_t datalen, int socket_id) {
    if (unsolResponse < 11000 && unsolResponse != 1009 && unsolResponse != 1010) {
        __android_log_print(LOG_INFO, TAG, "OnUnsolicitedResponse code=%d len=%zu sock=%d", unsolResponse, datalen, socket_id);
    }
    g_real_env->OnUnsolicitedResponse(unsolResponse, data, datalen, socket_id);
}

const void *RIL_Init(const struct RIL_Env *env, int argc, char **argv) {
    const char *impl = "/vendor/lib64/libsec-ril-impl.so";
    __android_log_print(LOG_INFO, TAG, "loading real RIL from %s", impl);
    void *h = dlopen(impl, RTLD_NOW);
    if (!h) {
        __android_log_print(LOG_ERR, TAG, "dlopen(%s) failed: %s", impl, dlerror());
        return NULL;
    }
    typedef const void *(*init_fn_t)(const struct RIL_Env *, int, char **);
    init_fn_t real_init = (init_fn_t)dlsym(h, "RIL_Init");
    if (!real_init) {
        __android_log_print(LOG_ERR, TAG, "dlsym(RIL_Init) failed: %s", dlerror());
        return NULL;
    }
    g_real_env = env;
    g_wrap_env = *env;
    g_wrap_env.OnRequestComplete = wrap_OnRequestComplete;

    struct RIL_RadioFunctions_Slot *funcs = (struct RIL_RadioFunctions_Slot *)real_init(&g_wrap_env, argc, argv);
    if (!funcs) {
        __android_log_print(LOG_ERR, TAG, "real RIL_Init returned null");
        return NULL;
    }
    g_real_onRequest0 = funcs[0].onRequest;
    if (g_real_onRequest0) {
        g_impl_base = (uintptr_t)g_real_onRequest0 - 0x20a4c8;
        g_set_enable_unsol = (SetEnableUnsol_fn)dlsym(h, "_ZN6SecRil22SetEnableUnsolResponseEb");
        g_get_sound_mgr = (GetSoundMgr_fn)dlsym(h, "_ZN6SecRil15GetSoundManagerEv");
        g_create_msg = (CreateMsg_fn)dlsym(h, "_Z13CreateMessageP7HandleriP6Object");
        g_mp_set_clock = (MpInt_fn)dlsym(h, "_ZN10ModemProxy12SetClockCtrlEP7Messagei");
        g_mp_set_mute = (MpInt_fn)dlsym(h, "_ZN10ModemProxy7SetMuteEP7Message10MuteStatus");
        g_mp_set_mode = (MpInt2_fn)dlsym(h, "_ZN10ModemProxy12SetAudioModeEP7Messageii");
        g_mp_set_path = (MpInt2_fn)dlsym(h, "_ZN10ModemProxy12SetAudioPathEP7Messageii");
        g_mp_set_vol = (MpInt2_fn)dlsym(h, "_ZN10ModemProxy9SetVolumeEP7Messageii");
    }
    funcs[0].onRequest = wrap_onRequest0;
    __android_log_print(LOG_INFO, TAG, "installed onRequest hook for Slot 0");

    if (funcs[1].version == funcs[0].version && funcs[1].onRequest != NULL) {
        g_real_onRequest1 = funcs[1].onRequest;
        funcs[1].onRequest = wrap_onRequest1;
        __android_log_print(LOG_INFO, TAG, "installed onRequest hook for Slot 1");
    }
    return funcs;
}
