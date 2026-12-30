#ifndef MININCM_APPLE_AUDIO_H
#define MININCM_APPLE_AUDIO_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/*
 * MiniNCM Apple audio host ABI (thin C bridge over ncm-ffi / ncm-playback).
 *
 * Exported only by iOS and macOS builds of ncm_ffi. Non-Apple builds do not
 * compile or export these symbols. This bridge owns no music or UI state:
 * playback truth stays in Rust PlayerState, and Swift only reports system
 * events with an explicit generation.
 *
 * Threading: all three functions may be called from any thread, including
 * system callbacks, and never initialize the Rust Player, open an audio
 * device, wait for a command reply, or block on a player mutex.
 */

/* Return codes (int32_t). */
enum {
  MININCM_APPLE_AUDIO_OK = 0,
  /* Event ignored: generation 0, stale generation, no active request, or the
   * Rust Player has not been started yet. Never a fake playback success. */
  MININCM_APPLE_AUDIO_IGNORED = 1,
  /* Null activator, unknown event code, or otherwise invalid argument. */
  MININCM_APPLE_AUDIO_INVALID_ARGUMENT = -1,
  /* Registration already completed; the first registered callback stays. */
  MININCM_APPLE_AUDIO_ALREADY_REGISTERED = -2,
  /* macOS has no AVAudioSession activator; non-null registration is rejected. */
  MININCM_APPLE_AUDIO_UNSUPPORTED = -3
};

/* Host output event codes for minincm_apple_audio_post_output_event(). */
enum {
  MININCM_APPLE_AUDIO_EVENT_BACKGROUNDED = 0,
  MININCM_APPLE_AUDIO_EVENT_INTERRUPTION_BEGAN = 1,
  MININCM_APPLE_AUDIO_EVENT_INTERRUPTION_ENDED_ALLOW_RESUME = 2,
  MININCM_APPLE_AUDIO_EVENT_INTERRUPTION_ENDED_DENY_RESUME = 3,
  MININCM_APPLE_AUDIO_EVENT_ROUTE_DISCONNECTED = 4,
  MININCM_APPLE_AUDIO_EVENT_ROUTE_CONNECTED = 5,
  MININCM_APPLE_AUDIO_EVENT_MEDIA_SERVICES_RESET = 6,
  MININCM_APPLE_AUDIO_EVENT_OUTPUT_FAILED = 7
};

/*
 * C callback configured by the Swift host for iOS AVAudioSession.
 * Return 0 when the session was configured (.playback) and activated, or a
 * non-zero status code on failure. It runs synchronously on the playback
 * control thread before opening or reopening audio output. It must be
 * non-blocking, thread-safe, must not unwind/throw, and must not call
 * blocking player APIs or own Flutter/Swift UI state.
 */
typedef int32_t (*minincm_apple_audio_session_activator_fn)(void);

/*
 * iOS: register the AVAudioSession activator before the first play request.
 * - NULL callback: returns INVALID_ARGUMENT and installs nothing.
 * - First non-null registration: returns OK; later calls (including other
 *   function pointers) return ALREADY_REGISTERED without replacing it.
 * - When the callback later returns non-zero, output open/rebuild fails
 *   visibly instead of playing silently.
 * - Without any registration, iOS playback open fails visibly.
 * macOS: NULL returns INVALID_ARGUMENT; non-null returns UNSUPPORTED.
 */
int32_t minincm_apple_audio_register_ios_session_activator(
    minincm_apple_audio_session_activator_fn activator);

/*
 * Query the current output request generation.
 * Returns 0 when no play request is active or the Rust Player has not been
 * created yet; it never creates the Player or opens audio.
 * Capture this value when a system event starts (for example at
 * INTERRUPTION_BEGAN) and pass that same captured generation to
 * INTERRUPTION_ENDED; do not re-query for the end callback.
 */
uint64_t minincm_apple_audio_output_generation(void);

/*
 * Deliver a host output event to an already-started Rust Player.
 * - Returns OK only when merged into the playback mailbox. This is not proof
 *   of resumed or paused playback; observe playback truth in Rust PlayerState.
 *   Duplicate system events are merged/deduplicated on the playback thread.
 * - Returns IGNORED for generation 0, stale generations, no active request,
 *   or a Player that has not been started; a late callback never affects a
 *   newer track and never fakes playback.
 * - Returns INVALID_ARGUMENT for an unknown event code.
 * - The call never initializes the Player or opens/rebuilds audio output.
 */
int32_t minincm_apple_audio_post_output_event(uint64_t generation,
                                              int32_t event);

#ifdef __cplusplus
}
#endif

#endif /* MININCM_APPLE_AUDIO_H */
