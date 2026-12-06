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
void lr_set_fast_forward(bool enabled);
/// Stops everything and unloads the game and the core. Safe to call at any point.
void lr_stop(void);

/// RetroPad bitmask for player 1 (bit n = RETRO_DEVICE_ID_JOYPAD n).
void lr_set_buttons(uint16_t mask);

/// Copies the latest frame (XRGB8888, 0x00RRGGBB) when `capacity` (in pixels) is large enough.
/// Always reports the frame size. Returns the frame sequence number (0 = no frame yet).
uint64_t lr_copy_frame(uint32_t *dst, size_t capacity, unsigned *width, unsigned *height);

bool lr_load_sram(const char *path);
/// Writes the battery save when it changed since the last load/save.
bool lr_save_sram(const char *path);
bool lr_save_state(const char *path);
bool lr_load_state(const char *path);
void lr_reset(void);

#endif
