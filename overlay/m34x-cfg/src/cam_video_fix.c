typedef unsigned long uint64_t;
#define NULL ((void *)0)
#define RTLD_NEXT ((void *)-1L)
#define EACCES 13

extern void *dlopen(const char *filename, int flags);
extern void *dlsym(void *handle, const char *symbol);
extern int *__errno_location(void);

static int is_dev_video(const char *path) {
    if (!path) return 0;
    const char *p = "/dev/video";
    for (int i = 0; p[i]; i++) {
        if (path[i] != p[i]) return 0;
    }
    return 1;
}

int open(const char *pathname, int flags, ...) {
    static int (*real_open)(const char *, int, unsigned int) = NULL;
    if (!real_open) real_open = (int (*)(const char *, int, unsigned int))dlsym(RTLD_NEXT, "open");
    if (is_dev_video(pathname)) {
        *__errno_location() = EACCES;
        return -1;
    }
    unsigned int mode = 0;
    if (flags & 0100 /* O_CREAT */) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, unsigned int);
        __builtin_va_end(ap);
    }
    return real_open(pathname, flags, mode);
}

int open64(const char *pathname, int flags, ...) {
    static int (*real_open64)(const char *, int, unsigned int) = NULL;
    if (!real_open64) real_open64 = (int (*)(const char *, int, unsigned int))dlsym(RTLD_NEXT, "open64");
    if (is_dev_video(pathname)) {
        *__errno_location() = EACCES;
        return -1;
    }
    unsigned int mode = 0;
    if (flags & 0100) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, unsigned int);
        __builtin_va_end(ap);
    }
    return real_open64(pathname, flags, mode);
}

int openat(int dirfd, const char *pathname, int flags, ...) {
    static int (*real_openat)(int, const char *, int, unsigned int) = NULL;
    if (!real_openat) real_openat = (int (*)(int, const char *, int, unsigned int))dlsym(RTLD_NEXT, "openat");
    if (is_dev_video(pathname)) {
        *__errno_location() = EACCES;
        return -1;
    }
    unsigned int mode = 0;
    if (flags & 0100) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, unsigned int);
        __builtin_va_end(ap);
    }
    return real_openat(dirfd, pathname, flags, mode);
}

int openat64(int dirfd, const char *pathname, int flags, ...) {
    static int (*real_openat64)(int, const char *, int, unsigned int) = NULL;
    if (!real_openat64) real_openat64 = (int (*)(int, const char *, int, unsigned int))dlsym(RTLD_NEXT, "openat64");
    if (is_dev_video(pathname)) {
        *__errno_location() = EACCES;
        return -1;
    }
    unsigned int mode = 0;
    if (flags & 0100) {
        __builtin_va_list ap;
        __builtin_va_start(ap, flags);
        mode = __builtin_va_arg(ap, unsigned int);
        __builtin_va_end(ap);
    }
    return real_openat64(dirfd, pathname, flags, mode);
}

typedef void (*audio_read_cb_t)(void *ctx);

static audio_read_cb_t real_cb = NULL;
static void *real_ctx = NULL;

static void wrapped_audio_read_cb(void *ctx) {
    uint64_t tpidr;
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(tpidr));
    uint64_t saved = *(volatile uint64_t *)(tpidr + 40);
    if (real_cb) {
        real_cb(ctx ? ctx : real_ctx);
    }
    __asm__ volatile("mrs %0, tpidr_el0" : "=r"(tpidr));
    *(volatile uint64_t *)(tpidr + 40) = saved;
}

void android_recorder_set_audio_read_cb(void *recorder, audio_read_cb_t cb, void *ctx) {
    static void (*real_fn)(void *, audio_read_cb_t, void *) = NULL;
    if (!real_fn) {
        real_fn = (void (*)(void *, audio_read_cb_t, void *))dlsym(RTLD_NEXT, "android_recorder_set_audio_read_cb");
        if (!real_fn) {
            void *h = dlopen("libmedia.so.1", 1 /* RTLD_LAZY */);
            if (h) {
                real_fn = (void (*)(void *, audio_read_cb_t, void *))dlsym(h, "android_recorder_set_audio_read_cb");
            }
        }
    }
    real_cb = cb;
    real_ctx = ctx;
    if (real_fn) {
        real_fn(recorder, wrapped_audio_read_cb, ctx);
    }
}
