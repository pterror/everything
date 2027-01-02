/* A library that has everything that core.lua handles, and that checks how it is used: see victim.c. */
typedef struct v_box v_box_t;
typedef struct v_group v_group_t;
typedef struct v_hooks v_hooks_t;
typedef _Bool v_bool_t;

typedef struct { int weight; float share; unsigned char kind; } v_item_t;
typedef struct { char text[4]; } v_label_t;
/* As `struct iovec`. */
typedef struct { unsigned char *bytes; unsigned long size; } v_slice_t;

typedef int (*v_visit_t)(v_box_t *box, unsigned index, void *data);
typedef void (*v_note_t)(const char *text, const v_item_t *items, unsigned count, void *data);

/* Boxes hold references to memory that isn't theirs. They count who has them. */
v_box_t *v_box_create(const unsigned char *bytes, unsigned length);
v_box_t *v_box_copy(const unsigned char *bytes, unsigned length);
void v_box_destroy(v_box_t *box);
v_box_t *v_box_empty(void);
unsigned v_box_sum(v_box_t *box);
const unsigned char *v_box_bytes(v_box_t *box, unsigned *length);
v_bool_t v_box_fill(v_box_t *box, unsigned char *out, unsigned *length);
int v_box_first(v_box_t *box, unsigned *first, unsigned *last);
const char *v_box_name(v_box_t *box);
/* One that belongs to the box, or NULL. */
v_box_t *v_box_inner(v_box_t *box);

/* Groups keep boxes. */
v_group_t *v_group_create(void);
void v_group_destroy(v_group_t *group);
v_bool_t v_group_add(v_group_t *group, v_box_t *box);
v_box_t *v_group_get(v_group_t *group, unsigned index);
v_box_t *v_group_peek(v_group_t *group, unsigned index);
unsigned v_group_count(v_group_t *group);
/* The sum of another box, after the first one of the group is gone. */
unsigned v_group_drop_first(v_group_t *group, v_box_t *other);
int v_group_finish(v_group_t *group);
/* Adds a box that the group makes itself. */
v_bool_t v_group_grow(v_group_t *group);
/* These two are NULL while the group is empty. */
const v_item_t *v_group_item(v_group_t *group);
const char *v_group_label(v_group_t *group);

/* Hooks keep callbacks. */
v_hooks_t *v_hooks_create(void);
void v_hooks_destroy(v_hooks_t *hooks);
void v_hooks_on_visit(v_hooks_t *hooks, v_visit_t visit, void *data);
void v_hooks_on_note(v_hooks_t *hooks, v_note_t note, void *data);
int v_hooks_run(v_hooks_t *hooks, v_group_t *group, unsigned rounds);

/* Plain memory. */
long v_items_sum(const v_item_t *items, unsigned count);
void v_items_fill(v_item_t *items, unsigned count);
void v_add(float *to, const float *from, unsigned count);
long v_gather(const v_slice_t *slices, unsigned count);
long v_scatter(const v_slice_t *slices, unsigned count, int value);
int v_flags(unsigned flags, int mode, float share);

/* Fills the text without an end; and how long it is, up to the end. */
void v_label_fill(v_label_t *label);
unsigned v_label_size(const v_label_t *label);

/* Things are named by ids. One that is gone has another generation, and `group` is the thing that it was made in, or 0. */
typedef struct { int index; unsigned short group, generation; } v_thing_t;
typedef struct { int index; unsigned generation; int kind; } v_pair_t;
typedef struct { float x, y; } v_point_t;
typedef struct { double x; float y, z; } v_place_t;
typedef struct { v_point_t corners[3]; int count; float round; } v_outline_t;
typedef struct {
	const char *name; v_point_t at; unsigned long long bits; void *user; int threads; float low, high; v_thing_t inside;
	v_outline_t outline; _Bool is_round; int cookie;
} v_thing_def_t;
typedef struct { v_thing_t thing; v_point_t at; const char *name; } v_event_t;
typedef struct { const v_event_t *events; int count; } v_events_t;
typedef struct { unsigned mark; unsigned count; } v_heap_t;
typedef float (*v_touch_t)(v_thing_t thing, v_point_t at, v_place_t place, float share, unsigned long long bits, void *user,
	void *data);
typedef struct { void (*point)(v_point_t at, int color, void *data); void (*text)(const char *text, void *data); int flags;
	void *data; } v_draw_t;

v_thing_def_t v_default_thing(void);
v_draw_t v_default_draw(void);
v_outline_t v_outline(float size);
v_bool_t v_thing_is_there(v_thing_t thing);
v_bool_t v_pair_is_there(v_pair_t pair);
v_bool_t v_point_is_good(v_point_t point);
v_thing_t v_thing_create(const v_thing_def_t *def);
/* Also all that is in it. */
void v_thing_destroy(v_thing_t thing);
v_thing_t v_thing_inside(v_thing_t thing);
v_point_t v_thing_at(v_thing_t thing);
void v_thing_move(v_thing_t thing, v_point_t to);
void v_thing_limit(v_thing_t thing, float low, float high);
void *v_thing_user(v_thing_t thing);
unsigned long long v_thing_bits(v_thing_t thing);
void v_thing_set_bits(v_thing_t thing, unsigned long long bits);
int v_thing_kind(v_thing_t thing);
int v_thing_corners(v_thing_t thing);
/* Only for those whose kind is 1, and 0 <= index < v_thing_corners. */
v_point_t v_thing_corner(v_thing_t thing, int index);
/* The second has to be in the first, and not be the same. */
v_pair_t v_thing_join(v_thing_t one, v_thing_t other);
int v_pair_kind(v_pair_t pair);
int v_things(v_thing_t *things, int room);
/* What moved since the last call. Valid until the next call. */
v_events_t v_moved(void);
/* The thing keeps the box and the callback. */
void v_thing_keep(v_thing_t thing, v_box_t *box);
void v_thing_on_touch(v_thing_t thing, v_touch_t touch, void *data);
float v_things_touch(void);
/* Calls it for each thing until it gives 0. */
void v_each(v_touch_t touch, void *data);
void v_draw(v_draw_t *draw);
v_heap_t v_heap_create(void);
void v_heap_destroy(v_heap_t *heap);
unsigned v_heap_add(v_heap_t *heap);

/* Writes what every thing is, if there's room, and returns how many bytes that takes. Loading trusts them. */
int v_things_save(unsigned char *image, int room);
void v_things_load(const unsigned char *image, int size);
/* The bytes of its name, until the next call. */
const unsigned char *v_thing_letters(v_thing_t thing);
int v_thing_length(v_thing_t thing);
void v_thing_spell(v_thing_t thing, const unsigned char *letters, int length);

/* What memories of a struct have to do with each other. */
typedef struct { const v_point_t *points; const int *corners; const unsigned char *colors; int point_count, triangle_count; } v_surface_t;
typedef struct { const float *heights; const unsigned char *cells; int across, down; } v_grid_t;
typedef struct { const v_item_t *some; int some_count; const v_item_t *others; int other_count; } v_parts_t;
typedef struct { v_box_t *box; float scale; } v_frame_t;
/* Three corners for each triangle, each below point_count, and one color, or NULL for no colors. Returns the sum of all. */
int v_surface_sum(const v_surface_t *surface);
/* across * down heights, and a cell between each four of them. */
float v_grid_sum(const v_grid_t *grid);
/* From one to four in both together. */
int v_parts_sum(const v_parts_t *parts);
unsigned v_frames_sum(const v_frame_t *frames, int count);
/* The points are farther than 0.01 from each other, `along` has a length of 1, and `is_sure` has to be true. */
float v_line(v_point_t from, v_point_t to, v_point_t along, v_bool_t is_sure);
/* Each point is farther than 0.01 from the next one. */
float v_loop(const v_point_t *points, int count);

/* Its argument has more than registers have room for. It has to answer 0 to 10. */
typedef struct { double x, y, z; int kind; } v_solid_t;
typedef int (*v_weigh_t)(v_solid_t solid, int index, v_thing_t thing, v_solid_t other, float share, long long last, void *data);
int v_weigh(v_weigh_t weigh, void *data);

/* A tape is only complete after v_thing_stop. The thing keeps it, and can't be limited any more. */
typedef struct v_tape v_tape_t;
v_tape_t *v_tape_create(void);
void v_tape_destroy(v_tape_t *tape);
void v_thing_record(v_thing_t thing, v_tape_t *tape);
void v_thing_stop(v_thing_t thing);
int v_tape_length(v_tape_t *tape);
/* What the thing is in, or itself. */
v_thing_t v_thing_outer(v_thing_t thing);
/* Only if the kind of v_thing_outer is 1. */
int v_thing_ask_outer(v_thing_t thing);

/* Says it wrote more than there was room for. */
void v_lie(unsigned char *out, unsigned *length);

const char *v_version(void);

/* Never returns. */
__attribute__((noreturn)) void v_stop(void);

/* For the tests: how many objects there are. */
unsigned v_alive(void);

/* A film is read through its fields. `rows` are `lengths` bytes long, and the pictures and the maker are its own. */
typedef struct { const char *name; int year; } v_maker_t;
typedef struct { int num, den; } v_ratio_t;
typedef struct { int width; float share; const char *title; v_ratio_t rate; } v_picture_t;
typedef struct {
	unsigned mark; int width, state; long long start; double speed; v_ratio_t rate; int sizes[3];
	unsigned char *rows[2]; int lengths[2]; v_maker_t *maker; unsigned count; v_picture_t **pictures;
} v_film_t;
/* The code is one of an error if it's below 0, and then there's no film. */
int v_film_open(v_film_t **film, int code);
v_film_t *v_film_new(void);
void v_film_end(v_film_t **film);
int v_film_add(v_film_t *film, int width);
/* 0, or the length of the rows as it was not expected. */
int v_film_size(unsigned char *const rows[2], const int lengths[2], int width);
/* The same lengths, in a larger type. */
int v_film_long(const long long lengths[2]);
/* A copy of its title, which has to be given back. Stops the program if there's none. */
int v_film_tell(const v_maker_t *maker, char **text);
int v_film_tell_not(const v_film_t *film);
void v_text_free(void *text);
void v_film_turn(v_film_t *film, int length);
int v_film_state(v_film_t *film);

/* What a slip and a parcel hold depends on `kind`: 0 nothing but the number, 1 the text, 2 the maker, 3 the list. `loose` is what
   is there as a number, whatever it is. */
typedef struct { short kind; union { const char *text; v_maker_t *maker; }; } v_slip_t;
typedef struct { int kind; union { long long number; const char *text; v_picture_t *picture; }; } v_tag_t;
/* `bytes`: the first has `lines` times `line[0]`, and the second always 16. */
typedef struct { int lines; short line[2]; unsigned char *bytes[2]; } v_stamp_t;
typedef struct {
	unsigned mark; int kind;
	union { int number; unsigned loose; const char *text; v_maker_t *maker; struct { unsigned count; v_slip_t *slips; } list; void *unsaid; } holds;
	v_tag_t tag; unsigned count; v_slip_t **others; v_stamp_t stamp;
} v_parcel_t;
v_parcel_t *v_parcel_new(void);
void v_parcel_end(v_parcel_t *parcel);
/* Frees what was in it. */
void v_parcel_fill(v_parcel_t *parcel, int kind);

/* A locker has a drawer, which belongs to it. Each can only be emptied once, and isn't looked at after that. */
typedef struct v_locker v_locker_t;
typedef struct v_drawer v_drawer_t;
v_locker_t *v_locker_create(void);
void v_locker_destroy(v_locker_t *locker);
/* `destruction_callback` is called by v_locker_destroy. */
void v_locker_set_destruction_callback(v_locker_t *locker, void (*destruction_callback)(void));
v_drawer_t *v_locker_drawer(v_locker_t *locker);
int v_drawer_look(v_drawer_t *drawer);
void v_drawer_empty(v_drawer_t *drawer);
int v_locker_look(v_locker_t *locker);
void v_empty_two_lockers(v_box_t *unrelated_box, v_locker_t *first, v_locker_t *second);

/* `row_bytes` are `byte_count` bytes, which are at least `row_count` rows of 4096 bytes. */
typedef struct { unsigned long long row_count, byte_count; const unsigned char *row_bytes; } v_row_buffer_t;
/* The sum of the first byte of each row. `before_row_is_read` is called before each row, and the rows mustn't change until the end. */
int v_sum_first_bytes_of_rows(const v_row_buffer_t *rows, int (*before_row_is_read)(int row));

/* The caller releases `cell_bytes`, which are `raster_width * raster_height` bytes, and `unmeasured_memory`, also after an error. */
typedef enum { V_RASTER_RESULT_MADE, V_RASTER_RESULT_FAILED } v_raster_result_t;
typedef struct { unsigned char *cell_bytes, *unmeasured_memory; unsigned raster_width, raster_height; } v_raster_t;
v_raster_result_t v_raster_make(v_raster_t *raster, v_bool_t returns_failure, v_bool_t is_too_large_to_copy);

/* A report is written with `writer_function`, which gets the report and finds its output in `writer_data`. */
typedef struct v_report_t v_report_t;
struct v_report_t { int report_number; int (*writer_function)(const unsigned char *written_bytes, unsigned long written_size, const v_report_t *report); void *writer_data; };
/* The caller releases `output_bytes` with v_text_free. */
typedef struct { unsigned char *output_bytes; unsigned long output_size; } v_report_output_t;
int v_append_to_report_output(const unsigned char *written_bytes, unsigned long written_size, const v_report_t *report);
/* Calls `before_writing` first. Returns 0 if nothing could be written. */
int v_report_write(const v_report_t *report, int (*before_writing)(void));
int v_report_get_number(const v_report_t *report);

/* What these return or write to `bytes` and `message` is new, and the caller releases it with v_text_free. NULL or -1 if `count` is 0, or
   `text` is empty. */
char *v_new_copy_of_text(const char *text);
unsigned char *v_new_bytes_with_length_output(unsigned count, unsigned long *length);
int v_write_new_bytes(unsigned count, unsigned char **bytes);
void v_write_new_bytes_and_length(unsigned count, unsigned char **bytes, unsigned long *length);
/* Returns 1 and writes a message if `fails` isn't 0. */
int v_fail_with_new_message(int fails, char **message);
/* Each reads at `*position` and moves it forward, at most to the end. The word is new, or NULL if there is none. */
char *v_take_next_word(const char **position);
int v_take_next_byte(const unsigned char **position, unsigned long *remaining);
int v_take_two_bytes(const unsigned char **position, int length);
/* Breaks that promise. */
void v_move_past_end(const char **position);
