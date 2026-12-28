#ifndef CMPlayback_h
#define CMPlayback_h

#include <stdint.h>

typedef struct CMPlayer CMPlayer;
typedef struct CMRender CMRender;

CMPlayer *cm_player_create(void);
void cm_player_destroy(CMPlayer *player);
int cm_load(CMPlayer *player, const char *path);
void cm_stop(CMPlayer *player);
void cm_pause(CMPlayer *player, int paused);
void cm_seek(CMPlayer *player, double seconds);
void cm_set(CMPlayer *player, const char *property, const char *value);
double cm_number(CMPlayer *player, const char *property);
int cm_flag(CMPlayer *player, const char *property);
char *cm_string(CMPlayer *player, const char *property);
void cm_free_string(char *string);
int cm_events(CMPlayer *player);
const char *cm_last_error(CMPlayer *player);
void cm_add_subtitle(CMPlayer *player, const char *path);

CMRender *cm_renderer_create(CMPlayer *player);
void cm_renderer_destroy(CMRender *renderer);
int cm_renderer_needs_frame(CMRender *renderer);
void cm_renderer_draw(CMRender *renderer, int width, int height);
void cm_renderer_swap(CMRender *renderer);

#endif
