#include "LRCore.h"
#include "libretro_min.h"

#include <AudioToolbox/AudioToolbox.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

// ---------------------------------------------------------------------------------------------
// Core symbols

typedef struct {
    void *handle;
    void (*init)(void);
    void (*deinit)(void);
    void (*get_system_info)(struct retro_system_info *);
    void (*get_system_av_info)(struct retro_system_av_info *);
    void (*set_environment)(retro_environment_t);
    void (*set_video_refresh)(retro_video_refresh_t);
    void (*set_audio_sample)(retro_audio_sample_t);
    void (*set_audio_sample_batch)(retro_audio_sample_batch_t);
    void (*set_input_poll)(retro_input_poll_t);
    void (*set_input_state)(retro_input_state_t);
    void (*set_controller_port_device)(unsigned, unsigned);
    void (*reset)(void);
    void (*run)(void);
    size_t (*serialize_size)(void);
    bool (*serialize)(void *, size_t);
    bool (*unserialize)(const void *, size_t);
    bool (*load_game)(const struct retro_game_info *);
    void (*unload_game)(void);
    void *(*get_memory_data)(unsigned);
    size_t (*get_memory_size)(unsigned);
    // Optional (every core exports them, but some ignore them).
    void (*cheat_reset)(void);
    void (*cheat_set)(unsigned, bool, const char *);
} Core;

static Core core;
static bool core_inited = false;
static bool game_loaded = false;
static void *game_data = NULL;
static char game_path[4096];
static char system_dir[4096];
static char save_dir[4096];
static struct retro_system_av_info av;
static int pixel_format = RETRO_PIXEL_FORMAT_0RGB1555;

static pthread_mutex_t core_mutex = PTHREAD_MUTEX_INITIALIZER;
static pthread_mutex_t frame_mutex = PTHREAD_MUTEX_INITIALIZER;

static char last_error[512] = "";

static void set_error(const char *fmt, ...) {
    va_list args;
    va_start(args, fmt);
    vsnprintf(last_error, sizeof(last_error), fmt, args);
    va_end(args);
    fprintf(stderr, "[LRCore] %s\n", last_error);
}

const char *lr_last_error(void) { return last_error; }

// ---------------------------------------------------------------------------------------------
// Core options, declared by the core with SET_VARIABLES ("Description; default|other|...").
// Values chosen by the user are passed as overrides before the game is loaded, and can be
// changed while running (the core picks them up through GET_VARIABLE_UPDATE).

#define MAX_OPTIONS 256
#define MAX_OPTION_VALUES 128

typedef struct {
    char *key;
    char *desc;
    char *values[MAX_OPTION_VALUES];
    int value_count;
    int current;
} Option;

static Option options[MAX_OPTIONS];
static int option_count = 0;
static bool options_updated = false;

static struct { char *key; char *value; } overrides[MAX_OPTIONS];
static int override_count = 0;

static void options_clear(void) {
    for (int i = 0; i < option_count; i++) {
        free(options[i].key);
        free(options[i].desc);
        for (int j = 0; j < options[i].value_count; j++) free(options[i].values[j]);
        memset(&options[i], 0, sizeof(Option));
    }
    option_count = 0;
    options_updated = false;
}

void lr_clear_option_overrides(void) {
    for (int i = 0; i < override_count; i++) {
        free(overrides[i].key);
        free(overrides[i].value);
    }
    override_count = 0;
}

static void override_put(const char *key, const char *value) {
    for (int i = 0; i < override_count; i++) {
        if (strcmp(overrides[i].key, key) == 0) {
            free(overrides[i].value);
            overrides[i].value = strdup(value);
            return;
        }
    }
    if (override_count >= MAX_OPTIONS) return;
    overrides[override_count].key = strdup(key);
    overrides[override_count].value = strdup(value);
    override_count++;
}

void lr_add_option_override(const char *key, const char *value) {
    if (key && value) override_put(key, value);
}

static const char *override_get(const char *key) {
    for (int i = 0; i < override_count; i++) {
        if (strcmp(overrides[i].key, key) == 0) return overrides[i].value;
    }
    return NULL;
}

static Option *option_find(const char *key) {
    for (int i = 0; i < option_count; i++) {
        if (strcmp(options[i].key, key) == 0) return &options[i];
    }
    return NULL;
}

static int option_value_index(const Option *option, const char *value) {
    for (int j = 0; j < option->value_count; j++) {
        if (strcmp(option->values[j], value) == 0) return j;
    }
    return -1;
}

static void options_declare(const struct retro_variable *vars) {
    for (; vars && vars->key; vars++) {
        if (!vars->value) continue;
        const char *semi = strchr(vars->value, ';');
        if (!semi) continue;

        Option *option = option_find(vars->key);
        if (!option) {
            if (option_count >= MAX_OPTIONS) continue;
            option = &options[option_count++];
            option->key = strdup(vars->key);
        } else {
            free(option->desc);
            for (int j = 0; j < option->value_count; j++) free(option->values[j]);
            option->value_count = 0;
        }
        option->desc = strndup(vars->value, (size_t)(semi - vars->value));

        const char *cursor = semi + 1;
        while (*cursor == ' ') cursor++;
        while (*cursor && option->value_count < MAX_OPTION_VALUES) {
            const char *bar = strchr(cursor, '|');
            size_t len = bar ? (size_t)(bar - cursor) : strlen(cursor);
            option->values[option->value_count++] = strndup(cursor, len);
            if (!bar) break;
            cursor = bar + 1;
        }
        if (option->value_count == 0) option->values[option->value_count++] = strdup("");

        option->current = 0;
        const char *wanted = override_get(option->key);
        if (wanted) {
            int index = option_value_index(option, wanted);
            if (index >= 0) option->current = index;
        }
    }
}

static bool options_get(struct retro_variable *var) {
    if (!var || !var->key) return false;
    Option *option = option_find(var->key);
    if (!option) {
        var->value = NULL;
        return false;
    }
    var->value = option->values[option->current];
    return true;
}

int lr_option_count(void) { return option_count; }

const char *lr_option_key(int i) { return (i >= 0 && i < option_count) ? options[i].key : ""; }

const char *lr_option_desc(int i) { return (i >= 0 && i < option_count) ? options[i].desc : ""; }

int lr_option_value_count(int i) { return (i >= 0 && i < option_count) ? options[i].value_count : 0; }

const char *lr_option_value(int i, int j) {
    if (i < 0 || i >= option_count || j < 0 || j >= options[i].value_count) return "";
    return options[i].values[j];
}

const char *lr_option_current(int i) {
    return (i >= 0 && i < option_count) ? options[i].values[options[i].current] : "";
}

bool lr_set_option(const char *key, const char *value) {
    if (!key || !value) return false;
    pthread_mutex_lock(&core_mutex);  // never while retro_run is executing
    bool ok = false;
    Option *option = option_find(key);
    if (option) {
        int index = option_value_index(option, value);
        if (index >= 0) {
            if (index != option->current) {
                option->current = index;
                options_updated = true;
            }
            override_put(key, value);
            ok = true;
        }
    }
    pthread_mutex_unlock(&core_mutex);
    return ok;
}

// ---------------------------------------------------------------------------------------------
// Video

static uint32_t *frame_buf = NULL;
static size_t frame_cap = 0;
static unsigned frame_w = 0, frame_h = 0;
static uint64_t frame_seq = 0;

static void video_cb(const void *data, unsigned width, unsigned height, size_t pitch) {
    if (!data || width == 0 || height == 0) return;  // NULL = duplicate previous frame

    pthread_mutex_lock(&frame_mutex);
    size_t needed = (size_t)width * height;
    if (needed > frame_cap) {
        uint32_t *grown = realloc(frame_buf, needed * sizeof(uint32_t));
        if (!grown) {
            pthread_mutex_unlock(&frame_mutex);
            return;
        }
        frame_buf = grown;
        frame_cap = needed;
    }

    for (unsigned y = 0; y < height; y++) {
        const uint8_t *row = (const uint8_t *)data + (size_t)y * pitch;
        uint32_t *dst = frame_buf + (size_t)y * width;
        switch (pixel_format) {
            case RETRO_PIXEL_FORMAT_XRGB8888:
                memcpy(dst, row, (size_t)width * 4);
                break;
            case RETRO_PIXEL_FORMAT_RGB565: {
                const uint16_t *src = (const uint16_t *)row;
                for (unsigned x = 0; x < width; x++) {
                    uint16_t p = src[x];
                    uint32_t r = (p >> 11) & 0x1f, g = (p >> 5) & 0x3f, b = p & 0x1f;
                    r = (r << 3) | (r >> 2);
                    g = (g << 2) | (g >> 4);
                    b = (b << 3) | (b >> 2);
                    dst[x] = (r << 16) | (g << 8) | b;
                }
                break;
            }
            default: {  // 0RGB1555
                const uint16_t *src = (const uint16_t *)row;
                for (unsigned x = 0; x < width; x++) {
                    uint16_t p = src[x];
                    uint32_t r = (p >> 10) & 0x1f, g = (p >> 5) & 0x1f, b = p & 0x1f;
                    r = (r << 3) | (r >> 2);
                    g = (g << 3) | (g >> 2);
                    b = (b << 3) | (b >> 2);
                    dst[x] = (r << 16) | (g << 8) | b;
                }
                break;
            }
        }
    }
    frame_w = width;
    frame_h = height;
    frame_seq++;
    pthread_mutex_unlock(&frame_mutex);
}

uint64_t lr_copy_frame(uint32_t *dst, size_t capacity, unsigned *width, unsigned *height) {
    pthread_mutex_lock(&frame_mutex);
    uint64_t seq = frame_seq;
    if (width) *width = frame_w;
    if (height) *height = frame_h;
    size_t needed = (size_t)frame_w * frame_h;
    if (seq != 0 && dst && needed > 0 && capacity >= needed) {
        memcpy(dst, frame_buf, needed * sizeof(uint32_t));
    }
    pthread_mutex_unlock(&frame_mutex);
    return seq;
}

// ---------------------------------------------------------------------------------------------
// Audio: lock-free ring buffer (emulation thread -> RemoteIO render thread)

#define RING_FRAMES 16384u  // power of two
static int16_t ring[RING_FRAMES * 2];
static _Atomic size_t ring_write = 0;
static _Atomic size_t ring_read = 0;
static AudioComponentInstance audio_unit = NULL;
static _Atomic bool audio_ok = false;
static _Atomic bool audio_muted = false;

void lr_set_muted(bool muted) { atomic_store(&audio_muted, muted); }

static size_t ring_fill(void) {
    return atomic_load_explicit(&ring_write, memory_order_acquire) -
           atomic_load_explicit(&ring_read, memory_order_acquire);
}

static size_t audio_batch_cb(const int16_t *data, size_t frames) {
    size_t w = atomic_load_explicit(&ring_write, memory_order_relaxed);
    size_t r = atomic_load_explicit(&ring_read, memory_order_acquire);
    size_t space = RING_FRAMES - (w - r);
    size_t n = frames < space ? frames : space;  // drop what does not fit (fast-forward)
    for (size_t i = 0; i < n; i++) {
        size_t idx = (w + i) & (RING_FRAMES - 1);
        ring[idx * 2] = data[i * 2];
        ring[idx * 2 + 1] = data[i * 2 + 1];
    }
    atomic_store_explicit(&ring_write, w + n, memory_order_release);
    return frames;
}

static void audio_sample_cb(int16_t left, int16_t right) {
    int16_t s[2] = {left, right};
    audio_batch_cb(s, 1);
}

static uint64_t now_ns(void);
static _Atomic uint64_t last_render_ns;
static _Atomic bool running;

static OSStatus render_cb(void *ref, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts,
                          UInt32 bus, UInt32 frames, AudioBufferList *io) {
    (void)ref; (void)flags; (void)ts; (void)bus;
    atomic_store_explicit(&last_render_ns, now_ns(), memory_order_relaxed);
    int16_t *out = (int16_t *)io->mBuffers[0].mData;
    size_t r = atomic_load_explicit(&ring_read, memory_order_relaxed);
    size_t w = atomic_load_explicit(&ring_write, memory_order_acquire);
    size_t avail = w - r;
    size_t n = frames < avail ? frames : avail;
    for (size_t i = 0; i < n; i++) {
        size_t idx = (r + i) & (RING_FRAMES - 1);
        out[i * 2] = ring[idx * 2];
        out[i * 2 + 1] = ring[idx * 2 + 1];
    }
    if (n < frames) memset(out + n * 2, 0, (frames - n) * 4);
    if (atomic_load_explicit(&audio_muted, memory_order_relaxed)) memset(out, 0, (size_t)frames * 4);
    atomic_store_explicit(&ring_read, r + n, memory_order_release);
    return noErr;
}

// All audio unit work (start, stop, restart) runs on one serial queue. Starting or stopping the
// RemoteIO unit can block for a long time when the system audio server misbehaves (after an
// interruption, a route change or a media services reset); doing it on the main thread froze the app
// when leaving a game.
static dispatch_queue_t audio_queue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("lemuroid.audio", DISPATCH_QUEUE_SERIAL);
    });
    return queue;
}

static double audio_rate = 44100.0;
static _Atomic uint64_t last_restart_ns = 0;

static uint64_t now_ns(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static void audio_unit_teardown(AudioComponentInstance unit) {
    if (!unit) return;
    AudioOutputUnitStop(unit);
    AudioUnitUninitialize(unit);
    AudioComponentInstanceDispose(unit);
}

// Runs on the audio queue.
static void audio_unit_create(void) {
    AudioComponentDescription desc = {0};
    desc.componentType = kAudioUnitType_Output;
    desc.componentSubType = kAudioUnitSubType_RemoteIO;
    desc.componentManufacturer = kAudioUnitManufacturer_Apple;
    AudioComponent comp = AudioComponentFindNext(NULL, &desc);
    AudioComponentInstance unit = NULL;
    if (!comp || AudioComponentInstanceNew(comp, &unit) != noErr) return;

    AudioStreamBasicDescription fmt = {0};
    fmt.mSampleRate = audio_rate > 0 ? audio_rate : 44100.0;
    fmt.mFormatID = kAudioFormatLinearPCM;
    fmt.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked;
    fmt.mChannelsPerFrame = 2;
    fmt.mBitsPerChannel = 16;
    fmt.mBytesPerFrame = 4;
    fmt.mFramesPerPacket = 1;
    fmt.mBytesPerPacket = 4;

    AURenderCallbackStruct cb = {render_cb, NULL};
    if (AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0,
                             &fmt, sizeof(fmt)) != noErr ||
        AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                             &cb, sizeof(cb)) != noErr ||
        AudioUnitInitialize(unit) != noErr || AudioOutputUnitStart(unit) != noErr) {
        fprintf(stderr, "[LRCore] audio output could not start\n");
        AudioComponentInstanceDispose(unit);
        return;
    }
    audio_unit = unit;
    atomic_store(&last_render_ns, now_ns());
    atomic_store(&audio_ok, true);
}

static void audio_start(double sample_rate) {
    atomic_store(&ring_write, 0);
    atomic_store(&ring_read, 0);
    atomic_store(&audio_ok, false);
    audio_rate = sample_rate > 0 ? sample_rate : 44100.0;
    dispatch_async(audio_queue(), ^{
        audio_unit_teardown(audio_unit);
        audio_unit = NULL;
        audio_unit_create();
    });
}

static void audio_stop(void) {
    atomic_store(&audio_ok, false);
    dispatch_async(audio_queue(), ^{
        AudioComponentInstance unit = audio_unit;
        audio_unit = NULL;
        audio_unit_teardown(unit);
    });
}

/// Recreates the audio output (after an interruption, route change or when it stalls).
void lr_audio_restart(void) {
    if (!atomic_load(&running)) return;
    atomic_store(&last_restart_ns, now_ns());
    atomic_store(&audio_ok, false);
    dispatch_async(audio_queue(), ^{
        AudioComponentInstance unit = audio_unit;
        audio_unit = NULL;
        audio_unit_teardown(unit);
        if (atomic_load(&running)) audio_unit_create();
    });
}

// ---------------------------------------------------------------------------------------------
// Input

static _Atomic uint16_t buttons = 0;

void lr_set_buttons(uint16_t mask) { atomic_store(&buttons, mask); }

// Touch screen (Nintendo DS): libretro pointer coordinates, -0x7fff..0x7fff over the whole frame.
static _Atomic int16_t pointer_x = 0;
static _Atomic int16_t pointer_y = 0;
static _Atomic bool pointer_pressed = false;

void lr_set_pointer(int16_t x, int16_t y, bool pressed) {
    atomic_store(&pointer_x, x);
    atomic_store(&pointer_y, y);
    atomic_store(&pointer_pressed, pressed);
}

static void input_poll_cb(void) {}

static int16_t input_state_cb(unsigned port, unsigned device, unsigned index, unsigned id) {
    if (port == 0 && index == 0 && (device & 0xff) == RETRO_DEVICE_POINTER) {
        switch (id) {
            case RETRO_DEVICE_ID_POINTER_X: return atomic_load(&pointer_x);
            case RETRO_DEVICE_ID_POINTER_Y: return atomic_load(&pointer_y);
            case RETRO_DEVICE_ID_POINTER_PRESSED: return atomic_load(&pointer_pressed) ? 1 : 0;
            default: return 0;
        }
    }
    if (port != 0 || (device & 0xff) != RETRO_DEVICE_JOYPAD) return 0;
    uint16_t mask = atomic_load(&buttons);
    if (id == RETRO_DEVICE_ID_JOYPAD_MASK) return (int16_t)mask;
    if (id > 15) return 0;
    return (mask >> id) & 1;
}

// ---------------------------------------------------------------------------------------------
// Environment

// Last error the core logged: shown when loading a game fails ("Failed to load bios at: …").
static char core_error[256] = "";

static void log_cb(enum retro_log_level level, const char *fmt, ...) {
    if (level < RETRO_LOG_WARN) return;
    va_list args;
    va_start(args, fmt);
    fprintf(stderr, "[core] ");
    vfprintf(stderr, fmt, args);
    va_end(args);
    if (level >= RETRO_LOG_ERROR) {
        va_start(args, fmt);
        vsnprintf(core_error, sizeof(core_error), fmt, args);
        va_end(args);
        size_t n = strlen(core_error);
        while (n > 0 && (core_error[n - 1] == '\n' || core_error[n - 1] == ' ')) core_error[--n] = '\0';
    }
}

static bool environment_cb(unsigned cmd, void *data) {
    cmd &= ~RETRO_ENVIRONMENT_EXPERIMENTAL;
    switch (cmd) {
        case RETRO_ENVIRONMENT_GET_CAN_DUPE:
            if (data) *(bool *)data = true;
            return true;
        case RETRO_ENVIRONMENT_GET_OVERSCAN:
            if (data) *(bool *)data = false;
            return true;
        case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
            if (!data) return false;
            int format = *(const int *)data;
            if (format < RETRO_PIXEL_FORMAT_0RGB1555 || format > RETRO_PIXEL_FORMAT_RGB565) return false;
            pixel_format = format;
            return true;
        }
        case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY:
            if (!data) return false;
            *(const char **)data = system_dir;
            return true;
        case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY:
            if (!data) return false;
            *(const char **)data = save_dir;
            return true;
        case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
            if (!data) return false;
            ((struct retro_log_callback *)data)->log = log_cb;
            return true;
        case RETRO_ENVIRONMENT_SET_VARIABLES:
            options_declare((const struct retro_variable *)data);
            return true;
        case RETRO_ENVIRONMENT_GET_VARIABLE:
            return options_get((struct retro_variable *)data);
        case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE:
            if (data) *(bool *)data = options_updated;
            options_updated = false;
            return true;
        case RETRO_ENVIRONMENT_SET_GEOMETRY:
            if (!data) return false;
            av.geometry = *(const struct retro_game_geometry *)data;
            return true;
        case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
            if (!data) return false;
            av = *(const struct retro_system_av_info *)data;
            return true;
        case RETRO_ENVIRONMENT_GET_LANGUAGE:
            if (data) *(unsigned *)data = 0;  // English
            return true;
        case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL:
        case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS:
        case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO:
        case RETRO_ENVIRONMENT_SET_MESSAGE:
        case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
        case RETRO_ENVIRONMENT_SHUTDOWN:
            return true;
        default:
            return false;
    }
}

// ---------------------------------------------------------------------------------------------
// Files

static void *read_file(const char *path, size_t *out_size) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    if (fseek(f, 0, SEEK_END) != 0) { fclose(f); return NULL; }
    long size = ftell(f);
    if (size < 0) { fclose(f); return NULL; }
    rewind(f);
    void *buf = malloc(size > 0 ? (size_t)size : 1);
    if (!buf) { fclose(f); return NULL; }
    if (size > 0 && fread(buf, 1, (size_t)size, f) != (size_t)size) {
        free(buf);
        fclose(f);
        return NULL;
    }
    fclose(f);
    *out_size = (size_t)size;
    return buf;
}

static bool write_file_atomic(const char *path, const void *data, size_t size) {
    char tmp[4200];
    snprintf(tmp, sizeof(tmp), "%s.tmp", path);
    FILE *f = fopen(tmp, "wb");
    if (!f) return false;
    bool ok = fwrite(data, 1, size, f) == size;
    ok = (fclose(f) == 0) && ok;
    if (!ok) { remove(tmp); return false; }
    return rename(tmp, path) == 0;
}

// ---------------------------------------------------------------------------------------------
// Loading

#define LOAD_SYM(field, name)                                         \
    do {                                                              \
        *(void **)(&core.field) = dlsym(core.handle, name);           \
        if (!core.field) {                                            \
            set_error("Core is missing symbol %s", name);             \
            dlclose(core.handle);                                     \
            memset(&core, 0, sizeof(core));                           \
            return false;                                             \
        }                                                             \
    } while (0)

bool lr_core_load(const char *core_path) {
    lr_stop();
    core.handle = dlopen(core_path, RTLD_NOW | RTLD_LOCAL);
    if (!core.handle) {
        const char *err = dlerror();
        set_error("Cannot open core: %s", err ? err : core_path);
        return false;
    }
    LOAD_SYM(init, "retro_init");
    LOAD_SYM(deinit, "retro_deinit");
    LOAD_SYM(get_system_info, "retro_get_system_info");
    LOAD_SYM(get_system_av_info, "retro_get_system_av_info");
    LOAD_SYM(set_environment, "retro_set_environment");
    LOAD_SYM(set_video_refresh, "retro_set_video_refresh");
    LOAD_SYM(set_audio_sample, "retro_set_audio_sample");
    LOAD_SYM(set_audio_sample_batch, "retro_set_audio_sample_batch");
    LOAD_SYM(set_input_poll, "retro_set_input_poll");
    LOAD_SYM(set_input_state, "retro_set_input_state");
    LOAD_SYM(set_controller_port_device, "retro_set_controller_port_device");
    LOAD_SYM(reset, "retro_reset");
    LOAD_SYM(run, "retro_run");
    LOAD_SYM(serialize_size, "retro_serialize_size");
    LOAD_SYM(serialize, "retro_serialize");
    LOAD_SYM(unserialize, "retro_unserialize");
    LOAD_SYM(load_game, "retro_load_game");
    LOAD_SYM(unload_game, "retro_unload_game");
    LOAD_SYM(get_memory_data, "retro_get_memory_data");
    LOAD_SYM(get_memory_size, "retro_get_memory_size");
    *(void **)(&core.cheat_reset) = dlsym(core.handle, "retro_cheat_reset");
    *(void **)(&core.cheat_set) = dlsym(core.handle, "retro_cheat_set");
    return true;
}

bool lr_game_load(const char *rom_path, const char *sys_dir, const char *sav_dir) {
    if (!core.handle) {
        set_error("No core loaded");
        return false;
    }
    snprintf(game_path, sizeof(game_path), "%s", rom_path);
    snprintf(system_dir, sizeof(system_dir), "%s", sys_dir);
    snprintf(save_dir, sizeof(save_dir), "%s", sav_dir);
    pixel_format = RETRO_PIXEL_FORMAT_0RGB1555;
    options_clear();
    memset(&av, 0, sizeof(av));

    core.set_environment(environment_cb);
    core.init();
    core_inited = true;
    core.set_video_refresh(video_cb);
    core.set_audio_sample(audio_sample_cb);
    core.set_audio_sample_batch(audio_batch_cb);
    core.set_input_poll(input_poll_cb);
    core.set_input_state(input_state_cb);

    struct retro_system_info info = {0};
    core.get_system_info(&info);

    struct retro_game_info game = {0};
    game.path = game_path;
    if (!info.need_fullpath) {
        size_t size = 0;
        game_data = read_file(game_path, &size);
        if (!game_data) {
            set_error("Cannot read the game file");
            return false;
        }
        game.data = game_data;
        game.size = size;
    }

    core_error[0] = '\0';
    if (!core.load_game(&game)) {
        if (core_error[0]) set_error("The core could not load this game: %s", core_error);
        else set_error("The core could not load this game");
        return false;
    }
    game_loaded = true;
    core.set_controller_port_device(0, RETRO_DEVICE_JOYPAD);
    core.get_system_av_info(&av);
    return true;
}

float lr_get_aspect(void) {
    if (av.geometry.aspect_ratio > 0.0f) return av.geometry.aspect_ratio;
    if (av.geometry.base_height > 0) return (float)av.geometry.base_width / (float)av.geometry.base_height;
    return 4.0f / 3.0f;
}

void lr_get_av_info(LRAVInfo *out) {
    if (!out) return;
    out->width = av.geometry.base_width;
    out->height = av.geometry.base_height;
    out->aspect = lr_get_aspect();
    out->fps = av.timing.fps;
    out->sampleRate = av.timing.sample_rate;
}

// ---------------------------------------------------------------------------------------------
// Emulation thread

static pthread_t emu_thread;
static bool thread_started = false;
static _Atomic bool running = false;
static _Atomic bool paused = false;
static _Atomic bool fast_forward = false;
static _Atomic int fast_forward_percent = 200;  // speed while fast-forwarding, in % of normal

static void sleep_ns(uint64_t ns) {
    struct timespec ts = {(time_t)(ns / 1000000000ULL), (long)(ns % 1000000000ULL)};
    nanosleep(&ts, NULL);
}

static void *emu_loop(void *arg) {
    (void)arg;
    double fps = av.timing.fps > 1.0 ? av.timing.fps : 60.0;
    uint64_t frame_ns = (uint64_t)(1e9 / fps);
    double rate = av.timing.sample_rate > 0 ? av.timing.sample_rate : 44100.0;
    size_t high_water = (size_t)(rate * 0.08);  // ~80 ms of queued audio
    if (high_water > RING_FRAMES - 4096) high_water = RING_FRAMES - 4096;
    uint64_t next = now_ns();

    while (atomic_load(&running)) {
        if (atomic_load(&paused)) {
            sleep_ns(10000000ULL);
            next = now_ns();
            continue;
        }

        pthread_mutex_lock(&core_mutex);
        core.run();
        pthread_mutex_unlock(&core_mutex);

        // Fast-forward runs at a fixed multiple of normal speed (not flat out: an unthrottled loop
        // starved the UI and audio threads and could freeze heavy games).
        bool fast = atomic_load(&fast_forward);
        int percent = atomic_load(&fast_forward_percent);
        next += fast ? frame_ns * 100 / (uint64_t)(percent > 100 ? percent : 100) : frame_ns;
        uint64_t t = now_ns();
        if (next > t) {
            sleep_ns(next - t);
        } else if (t - next > 100000000ULL) {
            next = t;  // fell far behind (e.g. app was suspended): resync
        }

        // Let audio drive the pace when the device consumes slower than we produce.
        // Only while the audio output is really consuming: when it stalls (interruption, audio server
        // trouble) the game must keep running, and the output is recreated.
        while (!fast && atomic_load(&audio_ok) && ring_fill() > high_water && atomic_load(&running) &&
               !atomic_load(&paused)) {
            uint64_t t2 = now_ns();
            uint64_t idle = t2 - atomic_load(&last_render_ns);
            if (idle > 300000000ULL) {
                if (idle > 1500000000ULL && t2 - atomic_load(&last_restart_ns) > 5000000000ULL) {
                    lr_audio_restart();
                }
                break;
            }
            sleep_ns(1000000ULL);
            next = now_ns();
        }
    }
    return NULL;
}

bool lr_start(void) {
    if (!game_loaded) {
        set_error("No game loaded");
        return false;
    }
    if (thread_started) return true;
    audio_start(av.timing.sample_rate);
    atomic_store(&last_restart_ns, 0);
    atomic_store(&paused, false);
    atomic_store(&fast_forward, false);
    atomic_store(&running, true);
    // Secondary threads get 512 KB of stack on iOS; heavier cores (melonDS, DeSmuME) need more.
    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 16 * 1024 * 1024);
    int created = pthread_create(&emu_thread, &attr, emu_loop, NULL);
    pthread_attr_destroy(&attr);
    if (created != 0) {
        atomic_store(&running, false);
        audio_stop();
        set_error("Cannot start emulation thread");
        return false;
    }
    thread_started = true;
    return true;
}

void lr_set_paused(bool value) { atomic_store(&paused, value); }

void lr_set_fast_forward(bool value) { atomic_store(&fast_forward, value); }

void lr_set_fast_forward_speed(int percent) {
    if (percent < 110) percent = 110;
    if (percent > 800) percent = 800;
    atomic_store(&fast_forward_percent, percent);
}

static uint8_t *sram_last = NULL;
static size_t sram_last_size = 0;

void lr_stop(void) {
    if (thread_started) {
        atomic_store(&running, false);
        pthread_join(emu_thread, NULL);
        thread_started = false;
    }
    audio_stop();
    if (game_loaded) {
        core.unload_game();
        game_loaded = false;
    }
    if (core_inited) {
        core.deinit();
        core_inited = false;
    }
    if (core.handle) dlclose(core.handle);
    memset(&core, 0, sizeof(core));
    free(game_data);
    game_data = NULL;
    free(sram_last);
    sram_last = NULL;
    sram_last_size = 0;
    options_clear();
    atomic_store(&buttons, 0);
    lr_set_pointer(0, 0, false);

    pthread_mutex_lock(&frame_mutex);
    frame_seq = 0;
    frame_w = frame_h = 0;
    pthread_mutex_unlock(&frame_mutex);
}

// ---------------------------------------------------------------------------------------------
// Saves

static void remember_sram_locked(void) {
    size_t size = core.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    void *mem = core.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    free(sram_last);
    sram_last = NULL;
    sram_last_size = 0;
    if (!mem || size == 0) return;
    sram_last = malloc(size);
    if (!sram_last) return;
    memcpy(sram_last, mem, size);
    sram_last_size = size;
}

bool lr_load_sram(const char *path) {
    if (!game_loaded) return false;
    size_t file_size = 0;
    void *data = read_file(path, &file_size);

    pthread_mutex_lock(&core_mutex);
    bool ok = false;
    size_t size = core.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    void *mem = core.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    if (data && mem && size > 0) {
        memcpy(mem, data, file_size < size ? file_size : size);
        ok = true;
    }
    remember_sram_locked();
    pthread_mutex_unlock(&core_mutex);

    free(data);
    return ok;
}

bool lr_save_sram(const char *path) {
    if (!game_loaded) return false;
    pthread_mutex_lock(&core_mutex);
    size_t size = core.get_memory_size(RETRO_MEMORY_SAVE_RAM);
    void *mem = core.get_memory_data(RETRO_MEMORY_SAVE_RAM);
    if (!mem || size == 0) {
        pthread_mutex_unlock(&core_mutex);
        return false;
    }
    if (sram_last && sram_last_size == size && memcmp(sram_last, mem, size) == 0) {
        pthread_mutex_unlock(&core_mutex);
        return true;  // unchanged
    }
    uint8_t *copy = malloc(size);
    if (!copy) {
        pthread_mutex_unlock(&core_mutex);
        return false;
    }
    memcpy(copy, mem, size);
    pthread_mutex_unlock(&core_mutex);

    bool ok = write_file_atomic(path, copy, size);
    if (ok) {
        free(sram_last);
        sram_last = copy;
        sram_last_size = size;
    } else {
        free(copy);
    }
    return ok;
}

bool lr_save_state(const char *path) {
    if (!game_loaded) return false;
    pthread_mutex_lock(&core_mutex);
    size_t size = core.serialize_size();
    void *buf = size > 0 ? malloc(size) : NULL;
    bool ok = buf && core.serialize(buf, size);
    pthread_mutex_unlock(&core_mutex);
    if (ok) ok = write_file_atomic(path, buf, size);
    if (!ok) set_error("Cannot save state");
    free(buf);
    return ok;
}

bool lr_load_state(const char *path) {
    if (!game_loaded) return false;
    size_t size = 0;
    void *buf = read_file(path, &size);
    if (!buf) {
        set_error("No saved state");
        return false;
    }
    pthread_mutex_lock(&core_mutex);
    bool ok = core.unserialize(buf, size);
    pthread_mutex_unlock(&core_mutex);
    free(buf);
    if (!ok) set_error("Cannot load state");
    return ok;
}

bool lr_load_state_data(const void *data, size_t size) {
    if (!game_loaded) return false;
    if (!data || size == 0) {
        set_error("No saved state");
        return false;
    }
    pthread_mutex_lock(&core_mutex);
    bool ok = core.unserialize(data, size);
    pthread_mutex_unlock(&core_mutex);
    if (!ok) set_error("Cannot load state");
    return ok;
}

// ---------------------------------------------------------------------------------------------
// Cheats

bool lr_cheats_supported(void) { return core.cheat_reset && core.cheat_set; }

void lr_cheat_reset(void) {
    if (!game_loaded || !core.cheat_reset) return;
    pthread_mutex_lock(&core_mutex);
    core.cheat_reset();
    pthread_mutex_unlock(&core_mutex);
}

void lr_cheat_set(unsigned index, bool enabled, const char *code) {
    if (!game_loaded || !core.cheat_set || !code) return;
    pthread_mutex_lock(&core_mutex);
    core.cheat_set(index, enabled, code);
    pthread_mutex_unlock(&core_mutex);
}

void lr_reset(void) {
    if (!game_loaded) return;
    pthread_mutex_lock(&core_mutex);
    core.reset();
    pthread_mutex_unlock(&core_mutex);
}
