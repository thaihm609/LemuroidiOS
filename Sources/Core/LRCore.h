// Small C front-end for one libretro core at a time (cores are embedded as frameworks
// and opened with dlopen). Called from Swift through the bridging header.
#ifndef LRCORE_H
#define LRCORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    unsigned width;
    unsigned height;
    float aspect;
    double fps;
    double sampleRate;
} LRAVInfo;

/// Description of the last failure (never NULL).
const char *lr_last_error(void);

bool lr_core_load(const char *core_path);
bool lr_game_load(const char *rom_path, const char *system_dir, const char *save_dir);
void lr_get_av_info(LRAVInfo *out);
float lr_get_aspect(void);

/// Starts the emulation thread and audio output.
bool lr_start(void);
void lr_set_paused(bool paused);
void lr_set_muted(bool muted);
void lr_audio_restart(void);
void lr_set_fast_forward(bool enabled);
/// Stops everything and unloads the game and the core. Safe to call at any point.
void lr_stop(void);

/// RetroPad bitmask for player 1 (bit n = RETRO_DEVICE_ID_JOYPAD n).
void lr_set_buttons(uint16_t mask);

/// Touch screen position in libretro pointer units (-0x7fff..0x7fff across the frame).
void lr_set_pointer(int16_t x, int16_t y, bool pressed);

/// Copies the latest frame (XRGB8888, 0x00RRGGBB) when `capacity` (in pixels) is large enough.
/// Always reports the frame size. Returns the frame sequence number (0 = no frame yet).
uint64_t lr_copy_frame(uint32_t *dst, size_t capacity, unsigned *width, unsigned *height);

/// Core options. Overrides must be added after lr_core_load and before lr_game_load.
void lr_clear_option_overrides(void);
void lr_add_option_override(const char *key, const char *value);
int lr_option_count(void);
const char *lr_option_key(int index);
const char *lr_option_desc(int index);
int lr_option_value_count(int index);
const char *lr_option_value(int index, int value_index);
const char *lr_option_current(int index);
/// Changes an option while the game runs. Returns false for an unknown key or value.
bool lr_set_option(const char *key, const char *value);

bool lr_load_sram(const char *path);
/// Writes the battery save when it changed since the last load/save.
bool lr_save_sram(const char *path);
bool lr_save_state(const char *path);
bool lr_load_state(const char *path);
/// Loads a state already read into memory (e.g. a gzip state from Lemuroid Android, uncompressed).
bool lr_load_state_data(const void *data, size_t size);
void lr_reset(void);

/// Cheats (Game Genie, Action Replay, GameShark… as the core understands them).
bool lr_cheats_supported(void);
void lr_cheat_reset(void);
/// Speed while fast-forwarding, in percent of normal speed (150 = 1.5×).
void lr_set_fast_forward_speed(int percent);
void lr_cheat_set(unsigned index, bool enabled, const char *code);

#endif
