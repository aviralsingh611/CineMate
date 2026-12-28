#include "CMPlayback.h"
#include <mpv/client.h>
#include <mpv/render_gl.h>
#include <dlfcn.h>
#include <stdlib.h>
#include <stdio.h>

struct CMPlayer {
    mpv_handle *handle;
    int last_error;
};

struct CMRender {
    mpv_render_context *context;
    void *gl_library;
};

CMPlayer *cm_player_create(void) {
    CMPlayer *player = calloc(1, sizeof(*player));
    if (!player) return NULL;
    player->handle = mpv_create();
    if (!player->handle) { free(player); return NULL; }

    mpv_set_option_string(player->handle, "config", "no");
    mpv_set_option_string(player->handle, "terminal", "no");
    mpv_set_option_string(player->handle, "vo", "libmpv");
    mpv_set_option_string(player->handle, "hwdec", "auto-safe");
    mpv_set_option_string(player->handle, "keep-open", "yes");
    mpv_set_option_string(player->handle, "idle", "yes");
    mpv_set_option_string(player->handle, "pause", "yes");
    mpv_set_option_string(player->handle, "input-default-bindings", "no");
    mpv_set_option_string(player->handle, "sub-auto", "fuzzy");
    mpv_set_option_string(player->handle, "osd-level", "0");
    mpv_set_option_string(player->handle, "sub-pos", "82");
    mpv_set_option_string(player->handle, "audio-client-name", "CineMate");
    if (mpv_initialize(player->handle) < 0) {
        mpv_destroy(player->handle);
        free(player);
        return NULL;
    }
    return player;
}

void cm_player_destroy(CMPlayer *player) {
    if (!player) return;
    mpv_terminate_destroy(player->handle);
    free(player);
}

int cm_load(CMPlayer *player, const char *path) {
    if (!player) return -1;
    const char *args[] = {"loadfile", path, "replace", NULL};
    return mpv_command(player->handle, args);
}

void cm_stop(CMPlayer *player) {
    if (!player) return;
    const char *args[] = {"stop", NULL};
    mpv_command(player->handle, args);
}

void cm_pause(CMPlayer *player, int paused) {
    if (!player) return;
    mpv_set_property(player->handle, "pause", MPV_FORMAT_FLAG, &paused);
}

void cm_seek(CMPlayer *player, double seconds) {
    if (!player) return;
    char position[48];
    snprintf(position, sizeof(position), "%.3f", seconds);
    const char *args[] = {"seek", position, "absolute+exact", NULL};
    mpv_command(player->handle, args);
}

void cm_set(CMPlayer *player, const char *property, const char *value) {
    if (!player) return;
    mpv_set_property_string(player->handle, property, value);
}

double cm_number(CMPlayer *player, const char *property) {
    double number = 0;
    if (player) mpv_get_property(player->handle, property, MPV_FORMAT_DOUBLE, &number);
    return number;
}

int cm_flag(CMPlayer *player, const char *property) {
    int flag = 0;
    if (player) mpv_get_property(player->handle, property, MPV_FORMAT_FLAG, &flag);
    return flag;
}

char *cm_string(CMPlayer *player, const char *property) {
    return player ? mpv_get_property_string(player->handle, property) : NULL;
}

void cm_free_string(char *string) { mpv_free(string); }

int cm_events(CMPlayer *player) {
    if (!player) return 0;
    int mask = 0;
    for (;;) {
        mpv_event *event = mpv_wait_event(player->handle, 0);
        if (event->event_id == MPV_EVENT_NONE) return mask;
        if (event->event_id == MPV_EVENT_FILE_LOADED) mask |= 1;
        if (event->event_id == MPV_EVENT_END_FILE) {
            mpv_event_end_file *ended = event->data;
            if (ended && ended->reason == MPV_END_FILE_REASON_ERROR) {
                player->last_error = ended->error;
                mask |= 2;
            } else if (ended && ended->reason == MPV_END_FILE_REASON_EOF) {
                mask |= 4;
            }
        }
        if (event->event_id == MPV_EVENT_VIDEO_RECONFIG || event->event_id == MPV_EVENT_AUDIO_RECONFIG) mask |= 8;
    }
}

const char *cm_last_error(CMPlayer *player) {
    return player ? mpv_error_string(player->last_error) : "Unable to initialize playback";
}

void cm_add_subtitle(CMPlayer *player, const char *path) {
    if (!player) return;
    const char *args[] = {"sub-add", path, "select", NULL};
    mpv_command(player->handle, args);
}

static void *gl_address(void *context, const char *symbol) {
    return dlsym(context, symbol);
}

CMRender *cm_renderer_create(CMPlayer *player) {
    if (!player) return NULL;
    CMRender *renderer = calloc(1, sizeof(*renderer));
    if (!renderer) return NULL;
    renderer->gl_library = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY);
    if (!renderer->gl_library) { free(renderer); return NULL; }
    mpv_opengl_init_params gl = {
        .get_proc_address = gl_address,
        .get_proc_address_ctx = renderer->gl_library
    };
    mpv_render_param parameters[] = {
        {MPV_RENDER_PARAM_API_TYPE, (void *)MPV_RENDER_API_TYPE_OPENGL},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl},
        {0, NULL}
    };
    if (mpv_render_context_create(&renderer->context, player->handle, parameters) < 0) {
        dlclose(renderer->gl_library);
        free(renderer);
        return NULL;
    }
    return renderer;
}

void cm_renderer_destroy(CMRender *renderer) {
    if (!renderer) return;
    mpv_render_context_free(renderer->context);
    dlclose(renderer->gl_library);
    free(renderer);
}

int cm_renderer_needs_frame(CMRender *renderer) {
    if (!renderer) return 0;
    return (mpv_render_context_update(renderer->context) & MPV_RENDER_UPDATE_FRAME) != 0;
}

void cm_renderer_draw(CMRender *renderer, int width, int height) {
    if (!renderer || width < 1 || height < 1) return;
    mpv_opengl_fbo fbo = { .fbo = 0, .w = width, .h = height, .internal_format = 0 };
    int flip = 1;
    mpv_render_param parameters[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
        {MPV_RENDER_PARAM_FLIP_Y, &flip},
        {0, NULL}
    };
    mpv_render_context_render(renderer->context, parameters);
}

void cm_renderer_swap(CMRender *renderer) {
    if (renderer) mpv_render_context_report_swap(renderer->context);
}
