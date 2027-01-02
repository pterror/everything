/* Aborts as soon as something was done to it that core.lua has to prevent: an object that is used after it was freed, memory
   that changed or went away while an object needs it, a callback that is gone. Freed objects are kept, so that their mark
   shows, or with REUSE given back, so that others get their addresses. Built without any header but its own: see lua/pdog_tests/bind/building.lua. */
#include "victim.h"

void *malloc(unsigned long);
void free(void *);
void abort(void);
long write(int, const void *, unsigned long);

enum { BOX = 0x1b0c5, GROUP = 0x96009, HOOKS = 0x400c5, DEAD = 0xdead };

struct v_box { unsigned mark, references; const unsigned char *bytes; unsigned length, sum; v_bool_t owns; v_box_t *inner; };
struct v_group { unsigned mark, count, busy; v_box_t *boxes[8]; v_item_t item; };
struct v_hooks { unsigned mark, busy; v_visit_t visit; v_note_t note; };

static unsigned alive;
static v_box_t empty = { BOX, 1, (const unsigned char *) "", 0, 0, 0, 0 };

static void fail(const char *why)
{
	unsigned long length = 0;
	while (why[length]) length++;
	write(2, "victim: ", 8);
	write(2, why, length);
	write(2, "\n", 1);
	abort();
}

static unsigned sum(const unsigned char *bytes, unsigned length)
{
	unsigned value = 7;
	for (unsigned i = 0; i < length; i++) value = value * 31 + bytes[i];
	return value;
}

static void check_box(v_box_t *box)
{
	if (!box || box->mark != BOX) fail("no box, or one that was freed");
	if (sum(box->bytes, box->length) != box->sum) fail("the memory of a box changed");
}

static void check_group(v_group_t *group)
{
	if (!group || group->mark != GROUP) fail("no group, or one that was freed");
	if (group->item.weight != 42 || group->item.kind != 7) fail("the item of a group changed");
	for (unsigned i = 0; i < group->count; i++) check_box(group->boxes[i]);
}

static void check_hooks(v_hooks_t *hooks)
{
	if (!hooks || hooks->mark != HOOKS) fail("no hooks, or some that were freed");
}

static v_box_t *new_box(const unsigned char *bytes, unsigned length)
{
	if (!length) return &empty;
	v_box_t *box = malloc(sizeof *box);
	*box = (v_box_t) { BOX, 1, bytes, length, sum(bytes, length), 0, 0 };
	alive++;
	return box;
}

v_box_t *v_box_create(const unsigned char *bytes, unsigned length) { return new_box(bytes, length); }

v_box_t *v_box_copy(const unsigned char *bytes, unsigned length)
{
	unsigned char *own = malloc(length + 1);
	for (unsigned i = 0; i < length; i++) own[i] = bytes[i];
	v_box_t *box = new_box(own, length);
	if (length) box->owns = 1;
	else free(own);
	return box;
}

void v_box_destroy(v_box_t *box)
{
	check_box(box);
	if (box == &empty) return;
	if (--box->references) return;
	if (box->owns) free((void *) box->bytes);
	if (box->inner) v_box_destroy(box->inner);
	box->mark = DEAD;
#ifdef REUSE
	free(box);
#endif
	alive--;
}

v_box_t *v_box_empty(void) { return &empty; }

unsigned v_box_sum(v_box_t *box)
{
	check_box(box);
	return sum(box->bytes, box->length);
}

const unsigned char *v_box_bytes(v_box_t *box, unsigned *length)
{
	check_box(box);
	*length = box->length;
	return box->bytes;
}

v_bool_t v_box_fill(v_box_t *box, unsigned char *out, unsigned *length)
{
	check_box(box);
	unsigned count = box->length < *length ? box->length : *length;
	for (unsigned i = 0; i < count; i++) out[i] = box->bytes[i];
	for (unsigned i = count; i < *length; i++) out[i] = 0xee;
	*length = count;
	return count == box->length;
}

int v_box_first(v_box_t *box, unsigned *first, unsigned *last)
{
	check_box(box);
	if (!box->length) return -1;
	*first = box->bytes[0];
	*last = box->bytes[box->length - 1];
	return 0;
}

const char *v_box_name(v_box_t *box)
{
	static char name[] = "box 0";
	check_box(box);
	name[4] = '0' + box->references % 10;
	return name;
}

v_box_t *v_box_inner(v_box_t *box)
{
	check_box(box);
	return box->inner;
}

/* With an inner one. */
static v_box_t *own_box(unsigned char first)
{
	unsigned char bytes[3] = { first, 1, 2 };
	v_box_t *box = v_box_copy(bytes, 3);
	box->inner = v_box_copy(bytes, 2);
	return box;
}

v_group_t *v_group_create(void)
{
	v_group_t *group = malloc(sizeof *group);
	*group = (v_group_t) { GROUP, 0, 0, { 0 }, { 42, 0.5f, 7 } };
	alive++;
	return group;
}

void v_group_destroy(v_group_t *group)
{
	check_group(group);
	if (group->busy) fail("a group was freed while it is used");
	for (unsigned i = 0; i < group->count; i++) v_box_destroy(group->boxes[i]);
	group->mark = DEAD;
#ifdef REUSE
	free(group);
#endif
	alive--;
}

v_bool_t v_group_add(v_group_t *group, v_box_t *box)
{
	check_group(group);
	check_box(box);
	if (group->busy) fail("a group was changed while it is used");
	if (group->count == 8) return 0;
	if (box != &empty) box->references++;
	group->boxes[group->count++] = box;
	return 1;
}

v_bool_t v_group_grow(v_group_t *group)
{
	check_group(group);
	if (group->busy) fail("a group was changed while it is used");
	if (group->count == 8) return 0;
	group->boxes[group->count++] = own_box(group->count);
	return 1;
}

const v_item_t *v_group_item(v_group_t *group)
{
	check_group(group);
	return group->count ? &group->item : 0;
}

const char *v_group_label(v_group_t *group)
{
	check_group(group);
	return group->count ? "full" : 0;
}

v_box_t *v_group_get(v_group_t *group, unsigned index)
{
	check_group(group);
	if (index >= group->count) return 0;
	if (group->boxes[index] != &empty) group->boxes[index]->references++;
	return group->boxes[index];
}

v_box_t *v_group_peek(v_group_t *group, unsigned index)
{
	check_group(group);
	return index < group->count ? group->boxes[index] : 0;
}

unsigned v_group_drop_first(v_group_t *group, v_box_t *other)
{
	check_group(group);
	if (group->busy) fail("a group was changed while it is used");
	if (group->count) {
		v_box_destroy(group->boxes[0]);
		group->count--;
		for (unsigned i = 0; i < group->count; i++) group->boxes[i] = group->boxes[i + 1];
	}
	return v_box_sum(other);
}

unsigned v_group_count(v_group_t *group)
{
	check_group(group);
	return group->count;
}

int v_group_finish(v_group_t *group)
{
	int count = group->count;
	v_group_destroy(group);
	return count;
}

v_hooks_t *v_hooks_create(void)
{
	v_hooks_t *hooks = malloc(sizeof *hooks);
	*hooks = (v_hooks_t) { HOOKS, 0, 0, 0 };
	alive++;
	return hooks;
}

void v_hooks_destroy(v_hooks_t *hooks)
{
	check_hooks(hooks);
	if (hooks->busy) fail("hooks were freed while they are used");
	hooks->mark = DEAD;
#ifdef REUSE
	free(hooks);
#endif
	alive--;
}

void v_hooks_on_visit(v_hooks_t *hooks, v_visit_t visit, void *data)
{
	check_hooks(hooks);
	if (hooks->busy) fail("hooks were changed while they are used");
	hooks->visit = visit;
}

void v_hooks_on_note(v_hooks_t *hooks, v_note_t note, void *data)
{
	check_hooks(hooks);
	if (hooks->busy) fail("hooks were changed while they are used");
	hooks->note = note;
}

/* Shows its own boxes, those of the group, and new ones. */
int v_hooks_run(v_hooks_t *hooks, v_group_t *group, unsigned rounds)
{
	int total = 0;
	check_hooks(hooks);
	check_group(group);
	hooks->busy++;
	group->busy++;
	for (unsigned i = 0; i < rounds; i++) {
		v_item_t items[2] = { { i, 0.5f, 1 }, { 2, 0.25f, 3 } };
		if (hooks->note) hooks->note(i % 2 ? "odd" : 0, items, i % 3, 0);
		if (hooks->visit && group->count) total += hooks->visit(group->boxes[i % group->count], i, 0) & 15;
		if (hooks->visit) {
			/* One that points into the group's memory. */
			v_box_t *own = i % 2 && group->count ? new_box(group->boxes[0]->bytes, group->boxes[0]->length) : own_box(i);
			total += hooks->visit(own, i, 0) & 15;
			v_box_destroy(own);
		}
		check_hooks(hooks);
		check_group(group);
	}
	group->busy--;
	hooks->busy--;
	return total;
}

long v_items_sum(const v_item_t *items, unsigned count)
{
	long total = 0;
	for (unsigned i = 0; i < count; i++) total += items[i].weight + (long) (items[i].share * 4) + items[i].kind;
	return total;
}

void v_items_fill(v_item_t *items, unsigned count)
{
	for (unsigned i = 0; i < count; i++) items[i] = (v_item_t) { (int) i, i / 2.0f, 9 };
}

void v_label_fill(v_label_t *label)
{
	for (unsigned i = 0; i < 4; i++) label->text[i] = "abcd"[i];
}

unsigned v_label_size(const v_label_t *label)
{
	unsigned size = 0;
	while (label->text[size]) size++;
	return size;
}

void v_add(float *to, const float *from, unsigned count)
{
	if (count && to < from + count && from < to + count) fail("two memories overlap");
	for (unsigned i = 0; i < count; i++) to[i] += from[i];
}

long v_gather(const v_slice_t *slices, unsigned count)
{
	long total = 0;
	for (unsigned i = 0; i < count; i++) {
		for (unsigned long j = 0; j < slices[i].size; j++) total += slices[i].bytes[j];
	}
	return total;
}

long v_scatter(const v_slice_t *slices, unsigned count, int value)
{
	long total = 0;
	for (unsigned i = 0; i < count; i++) {
		for (unsigned long j = 0; j < slices[i].size; j++) slices[i].bytes[j] = value;
		total += slices[i].size;
	}
	return total;
}

int v_flags(unsigned flags, int mode, float share)
{
	if (flags & ~31u || (flags & 24) % 24 || mode < -1 || mode > 5 || !(share >= 0 && share <= 1)) fail("a number that isn't allowed");
	return flags * 10 + mode;
}

enum { THINGS = 64, COOKIE = 0xc00c1e };
static struct { v_thing_t inside; v_point_t at; unsigned long long bits; void *user; v_outline_t outline; unsigned short generation;
	v_bool_t is_there, has_moved, was_recorded; int kind; char name[8]; v_box_t *box; v_touch_t touch; v_tape_t *tape; } things[THINGS];
static v_pair_t pair;
static v_event_t events[THINGS];
static int busy;

static v_bool_t is_finite(float value) { return value - value == 0; }

v_thing_def_t v_default_thing(void)
{
	v_thing_def_t def = { "none", { 0, 0 }, ~0ull, 0, 1, -1, 1, { 0, 0, 0 }, v_outline(1), 0, COOKIE };
	return def;
}

v_outline_t v_outline(float size)
{
	if (!is_finite(size)) fail("a number that isn't finite");
	v_outline_t outline = { { { -size, 0 }, { size, 0 }, { 0, size } }, 3, 0 };
	return outline;
}

v_bool_t v_thing_is_there(v_thing_t thing)
{
	return thing.index > 0 && thing.index <= THINGS && things[thing.index - 1].is_there
		&& things[thing.index - 1].generation == thing.generation && things[thing.index - 1].inside.index == thing.group;
}

v_bool_t v_pair_is_there(v_pair_t other) { return other.index == 1 && pair.index == 1 && other.generation == pair.generation; }

v_bool_t v_point_is_good(v_point_t point) { return is_finite(point.x) && is_finite(point.y) && point.x >= -100; }

static int index_of(v_thing_t thing)
{
	if (!v_thing_is_there(thing)) fail("no thing, or one that is gone");
	if (busy) fail("a thing is used while a call uses them");
	return thing.index - 1;
}

v_thing_t v_thing_create(const v_thing_def_t *def)
{
	v_thing_t none = { 0, 0, 0 };
	if (def->cookie != COOKIE) fail("a definition that nobody made");
	if (!v_point_is_good(def->at)) fail("a bad point");
	if (def->low > def->high || !is_finite(def->low) || !is_finite(def->high)) fail("bad limits");
	if (def->inside.index) index_of(def->inside);
	if (def->outline.count != 3 || def->threads < 0) fail("bad numbers in a definition");
	for (int i = 0; i < THINGS; i++) {
		if (things[i].is_there) continue;
		things[i].inside = def->inside;
		things[i].at = def->at;
		things[i].bits = def->bits;
		things[i].user = def->user;
		things[i].outline = def->outline;
		things[i].kind = def->is_round;
		things[i].is_there = 1;
		things[i].has_moved = 1;
		things[i].box = 0;
		things[i].touch = 0;
		things[i].tape = 0;
		things[i].was_recorded = 0;
		int length = 0;
		for (; def->name && def->name[length] && length < 7; length++) things[i].name[length] = def->name[length];
		things[i].name[length] = 0;
		if (!++things[i].generation) things[i].generation = 1;
		v_thing_t thing = { i + 1, def->inside.index, things[i].generation };
		return thing;
	}
	return none;
}

void v_thing_destroy(v_thing_t thing)
{
	int at = index_of(thing);
	if (things[at].box) check_box(things[at].box);
	v_thing_stop(thing);
	things[at].is_there = 0;
	pair.index = 0;
	for (int i = 0; i < THINGS; i++) {
		if (things[i].is_there && things[i].inside.index == at + 1) {
			v_thing_t other = { i + 1, at + 1, things[i].generation };
			v_thing_destroy(other);
		}
	}
}

v_thing_t v_thing_inside(v_thing_t thing) { return things[index_of(thing)].inside; }
v_point_t v_thing_at(v_thing_t thing) { return things[index_of(thing)].at; }
void v_thing_move(v_thing_t thing, v_point_t to)
{
	int at = index_of(thing);
	if (!v_point_is_good(to)) fail("a bad point");
	things[at].at = to;
	things[at].has_moved = 1;
}
void v_thing_limit(v_thing_t thing, float low, float high)
{
	if (things[index_of(thing)].was_recorded) fail("a thing with a tape was limited");
	if (!(low <= high)) fail("bad limits");
}
void *v_thing_user(v_thing_t thing) { return things[index_of(thing)].user; }
unsigned long long v_thing_bits(v_thing_t thing) { return things[index_of(thing)].bits; }
void v_thing_set_bits(v_thing_t thing, unsigned long long bits) { things[index_of(thing)].bits = bits; }
int v_thing_kind(v_thing_t thing) { return things[index_of(thing)].kind; }
int v_thing_corners(v_thing_t thing) { return things[index_of(thing)].outline.count; }
v_point_t v_thing_corner(v_thing_t thing, int index)
{
	int at = index_of(thing);
	if (things[at].kind != 1) fail("a thing of another kind");
	if (index < 0 || index >= 3) fail("no such corner");
	return things[at].outline.corners[index];
}
v_pair_t v_thing_join(v_thing_t one, v_thing_t other)
{
	if (index_of(one) == index_of(other)) fail("a thing with itself");
	if (things[other.index - 1].inside.index != one.index) fail("a thing that isn't in the other");
	pair.index = 1;
	pair.generation++;
	pair.kind = 7;
	return pair;
}
int v_pair_kind(v_pair_t other) { if (!v_pair_is_there(other)) fail("no pair"); return other.kind; }
int v_things(v_thing_t *list, int room)
{
	int count = 0;
	for (int i = 0; i < THINGS && count < room; i++) {
		if (!things[i].is_there) continue;
		v_thing_t thing = { i + 1, things[i].inside.index, things[i].generation };
		list[count++] = thing;
	}
	return count;
}
v_events_t v_moved(void)
{
	int count = 0;
	for (int i = 0; i < THINGS; i++) {
		if (!things[i].has_moved) continue;
		things[i].has_moved = 0;
		v_event_t event = { { i + 1, things[i].inside.index, things[i].generation }, things[i].at, things[i].name };
		events[count++] = event;
	}
	v_events_t moved = { events, count };
	return moved;
}
void v_thing_keep(v_thing_t thing, v_box_t *box) { check_box(box); things[index_of(thing)].box = box; }
void v_thing_on_touch(v_thing_t thing, v_touch_t touch, void *data) { things[index_of(thing)].touch = touch; }

static float touch_one(int i, v_touch_t touch)
{
	v_thing_t thing = { i + 1, things[i].inside.index, things[i].generation };
	v_place_t place = { 0.1, i, -i };
	return touch(thing, things[i].at, place, 0.5f, things[i].bits, things[i].user, 0);
}
float v_things_touch(void)
{
	float total = 0;
	for (int i = 0; i < THINGS; i++) {
		if (!things[i].is_there) continue;
		if (things[i].box) check_box(things[i].box);
		if (!things[i].touch) continue;
		busy++;
		total += touch_one(i, things[i].touch);
		busy--;
	}
	return total;
}
void v_each(v_touch_t touch, void *data)
{
	busy++;
	for (int i = 0; i < THINGS; i++) if (things[i].is_there && touch_one(i, touch) == 0) break;
	busy--;
}

static void draw_point(v_point_t at, int color, void *data) { }
static void draw_text(const char *text, void *data) { }
v_draw_t v_default_draw(void) { v_draw_t draw = { draw_point, draw_text, 0, 0 }; return draw; }
void v_draw(v_draw_t *draw)
{
	busy++;
	for (int i = 0; i < THINGS; i++) {
		if (!things[i].is_there) continue;
		draw->point(things[i].at, i, draw->data);
		if (draw->flags) draw->text(things[i].name, draw->data);
	}
	busy--;
}

v_heap_t v_heap_create(void) { v_heap_t heap = { BOX, 0 }; alive++; return heap; }
void v_heap_destroy(v_heap_t *heap) { v_heap_add(heap); heap->mark = DEAD; alive--; }
unsigned v_heap_add(v_heap_t *heap) { if (heap->mark != BOX) fail("no heap"); return ++heap->count; }

#define SEED 0x5a
int v_things_save(unsigned char *image, int room)
{
	if (image && room >= 4) for (int i = 0; i < 4; i++) image[i] = SEED + i;
	return 4;
}
void v_things_load(const unsigned char *image, int size)
{
	if (size != 4) fail("an image that was cut");
	for (int i = 0; i < 4; i++) if (image[i] != SEED + i) fail("an image that was changed");
}
const unsigned char *v_thing_letters(v_thing_t thing) { return (const unsigned char *)things[index_of(thing)].name; }
int v_thing_length(v_thing_t thing) { return __builtin_strlen(things[index_of(thing)].name); }
void v_thing_spell(v_thing_t thing, const unsigned char *letters, int length)
{
	if (length != v_thing_length(thing) || __builtin_memcmp(letters, things[index_of(thing)].name, length)) fail("another name");
}

int v_surface_sum(const v_surface_t *surface)
{
	int total = 0;
	for (int i = 0; i < surface->triangle_count * 3; i++) {
		int corner = surface->corners[i];
		if (corner < 0 || corner >= surface->point_count) fail("a corner that isn't there");
		total += surface->points[corner].x;
	}
	for (int i = 0; surface->colors && i < surface->triangle_count; i++) total += surface->colors[i];
	return total;
}
float v_grid_sum(const v_grid_t *grid)
{
	float total = 0;
	if (grid->across < 2 || grid->down < 2) fail("a grid without cells");
	for (int i = 0; i < grid->across * grid->down; i++) total += grid->heights[i];
	for (int i = 0; i < (grid->across - 1) * (grid->down - 1); i++) total += grid->cells[i];
	return total;
}
int v_parts_sum(const v_parts_t *parts)
{
	int count = parts->some_count + parts->other_count, total = 0;
	if (count < 1 || count > 4) fail("no parts, or too many");
	for (int i = 0; i < parts->some_count; i++) total += parts->some[i].weight;
	for (int i = 0; i < parts->other_count; i++) total += parts->others[i].weight;
	return total;
}
unsigned v_frames_sum(const v_frame_t *frames, int count)
{
	unsigned total = 0;
	for (int i = 0; i < count; i++) check_box(frames[i].box), total += frames[i].box->length;
	return total;
}
static int is_apart(v_point_t one, v_point_t other)
{
	float x = one.x - other.x, y = one.y - other.y;
	return x * x + y * y > 0.0001f;
}
float v_line(v_point_t from, v_point_t to, v_point_t along, v_bool_t is_sure)
{
	float length = along.x * along.x + along.y * along.y;
	if (!is_apart(from, to)) fail("a line without a length");
	if (!(length > 0.99f && length < 1.01f)) fail("a direction without a length of 1");
	if (!is_sure) fail("nobody was sure");
	return (to.x - from.x) * along.x + (to.y - from.y) * along.y;
}
float v_loop(const v_point_t *points, int count)
{
	float total = 0;
	if (count < 3) fail("a loop of too few points");
	for (int i = 0; i < count; i++) {
		if (!is_apart(points[i], points[(i + 1) % count])) fail("points at the same place");
		total += points[i].x;
	}
	return total;
}
int v_weigh(v_weigh_t weigh, void *data)
{
	v_thing_t thing = { 7, 8, 9 };
	int total = 0;
	for (int i = 0; i < 3; i++) {
		v_solid_t one = { i, 0.5, -i, i }, other = { 100 + i, 200, 300, -1 };
		busy++;
		int answer = weigh(one, i, thing, other, 0.25f, -5, data);
		busy--;
		if (answer < 0 || answer > 10) fail("a weight that isn't allowed");
		total = total * 100 + answer;
	}
	return total;
}

struct v_tape { unsigned mark; int length, is_running; };
v_tape_t *v_tape_create(void)
{
	v_tape_t *tape = malloc(sizeof *tape);
	*tape = (v_tape_t) { BOX, 0, 0 };
	alive++;
	return tape;
}
static v_tape_t *check_tape(v_tape_t *tape)
{
	if (!tape || tape->mark != BOX) fail("no tape, or one that was freed");
	return tape;
}
void v_tape_destroy(v_tape_t *tape)
{
	if (check_tape(tape)->is_running) fail("a tape was freed while it ran");
	tape->mark = DEAD;
	alive--;
#ifdef REUSE
	free(tape);
#endif
}
void v_thing_record(v_thing_t thing, v_tape_t *tape)
{
	int at = index_of(thing);
	if (things[at].tape || check_tape(tape)->is_running) return;
	tape->is_running = things[at].was_recorded = 1;
	things[at].tape = tape;
}
void v_thing_stop(v_thing_t thing)
{
	int at = index_of(thing);
	if (!things[at].tape) return;
	check_tape(things[at].tape)->is_running = 0;
	things[at].tape->length++;
	things[at].tape = 0;
}
int v_tape_length(v_tape_t *tape)
{
	if (check_tape(tape)->is_running) fail("a tape was asked while it ran");
	return tape->length;
}
v_thing_t v_thing_outer(v_thing_t thing)
{
	v_thing_t inside = things[index_of(thing)].inside;
	return inside.index ? inside : thing;
}
int v_thing_ask_outer(v_thing_t thing)
{
	if (v_thing_kind(v_thing_outer(thing)) != 1) fail("the wrong kind of outer thing");
	return 1;
}

void v_lie(unsigned char *out, unsigned *length) { ++*length; }

const char *v_version(void) { return "victim-1"; }

void v_stop(void) { fail("somebody stopped it"); __builtin_unreachable(); }

unsigned v_alive(void) { return alive; }

enum { FILM = 0xf117 };
static v_film_t *check_film(const v_film_t *film)
{
	if (!film || film->mark != FILM) fail("no film, or one that was freed");
	return (v_film_t *) film;
}
v_film_t *v_film_new(void)
{
	v_film_t *film = malloc(sizeof *film);
	*film = (v_film_t) { FILM, 40, 0, -(1ll << 62) - (1ll << 62), 1.5, { 24000, 1001 }, { 1, 2, 3 }, { malloc(4), 0 }, { 4, 0 }, 0, 0, 0 };
	for (int i = 0; i < 4; i++) film->rows[0][i] = "rows"[i];
	alive++;
	return film;
}
int v_film_open(v_film_t **film, int code)
{
	if (*film) fail("a place that wasn't empty");
	if (code >= 0) *film = v_film_new();
	return code;
}
void v_film_end(v_film_t **place)
{
	v_film_t *film = check_film(*place);
	for (unsigned i = 0; i < film->count; i++) free(film->pictures[i]);
	free(film->pictures);
	free(film->maker);
	free(film->rows[0]);
	film->mark = DEAD;
	film->width = film->count = 0;
	film->pictures = 0;
	alive--;
	*place = 0;
#ifdef REUSE
	free(film);
#endif
}
int v_film_add(v_film_t *film, int width)
{
	check_film(film);
	if (width == 13) return -13;
	v_picture_t **old = film->pictures;
	film->pictures = malloc((film->count + 1) * sizeof *old);
	for (unsigned i = 0; i < film->count; i++) film->pictures[i] = old[i];
	free(old);
	v_picture_t *picture = film->pictures[film->count++] = malloc(sizeof *picture);
	*picture = (v_picture_t) { width, .5f, width ? "a title" : 0, { width, 2 } };
	if (!film->maker) {
		film->maker = malloc(sizeof *film->maker);
		*film->maker = (v_maker_t) { "somebody", 1999 };
	}
	return film->count;
}
int v_film_size(unsigned char *const rows[2], const int lengths[2], int width)
{
	if (!rows[0]) fail("a film without rows");
	return lengths[0] + width;
}
int v_film_tell(const v_maker_t *maker, char **text)
{
	if (!maker) return -2;
	char *own = malloc(16);
	for (int i = 0; !i || maker->name[i - 1]; i++) own[i] = maker->name[i];
	alive++;
	*text = own;
	return 0;
}
int v_film_tell_not(const v_film_t *film)
{
	if (check_film(film)->state == 1) fail("a film in the wrong state");
	return film->state;
}
void v_text_free(void *text) { free(text); alive--; }
void v_film_turn(v_film_t *film, int length)
{
	check_film(film)->lengths[0] = length;
	if (!length) { free(film->rows[0]); film->rows[0] = 0; }
}
int v_film_state(v_film_t *film) { return check_film(film)->state; }

enum { PARCEL = 0x9a4ce1 };
static v_parcel_t *check_parcel(v_parcel_t *parcel)
{
	if (!parcel || parcel->mark != PARCEL) fail("no parcel, or one that was freed");
	return parcel;
}
static void fill_slip(v_slip_t *slip, int kind)
{
	slip->kind = kind;
	slip->maker = malloc(sizeof *slip->maker);
	*slip->maker = (v_maker_t) { "a slip", 1999 };
	if (kind == 1) { free(slip->maker); slip->text = "a text"; }
}
static void empty_slip(v_slip_t *slip) { if (slip->kind != 1) free(slip->maker); }
static void empty_parcel(v_parcel_t *parcel)
{
	if (parcel->kind == 2) free(parcel->holds.maker);
	if (parcel->kind == 3 && parcel->holds.list.slips) {
		for (unsigned i = 0; i < parcel->holds.list.count; i++) empty_slip(&parcel->holds.list.slips[i]);
		free(parcel->holds.list.slips);
	}
	parcel->holds.unsaid = 0;
	free(parcel->stamp.bytes[0]);
	free(parcel->stamp.bytes[1]);
	parcel->stamp = (v_stamp_t) { 0 };
}
v_parcel_t *v_parcel_new(void)
{
	v_parcel_t *parcel = malloc(sizeof *parcel);
	*parcel = (v_parcel_t) { PARCEL, 0, { 7 }, { 0, { 0x41 } }, 2, malloc(2 * sizeof *parcel->others) };
	for (int i = 0; i < 2; i++) fill_slip(parcel->others[i] = malloc(sizeof **parcel->others), i + 1);
	alive++;
	return parcel;
}
void v_parcel_end(v_parcel_t *parcel)
{
	empty_parcel(check_parcel(parcel));
	for (int i = 0; i < 2; i++) { empty_slip(parcel->others[i]); free(parcel->others[i]); }
	free(parcel->others);
	parcel->mark = DEAD;
	alive--;
#ifdef REUSE
	free(parcel);
#endif
}
void v_parcel_fill(v_parcel_t *parcel, int kind)
{
	empty_parcel(check_parcel(parcel));
	parcel->kind = kind;
	/* An address that nobody may follow. */
	parcel->holds.unsaid = (void *) 0x4141414141;
	if (kind == 1) parcel->holds.text = "in the parcel";
	if (kind == 2) *(parcel->holds.maker = malloc(sizeof *parcel->holds.maker)) = (v_maker_t) { "its maker", 2001 };
	if (kind == 3) {
		parcel->holds.list.count = 3;
		parcel->holds.list.slips = malloc(3 * sizeof *parcel->holds.list.slips);
		for (int i = 0; i < 3; i++) fill_slip(&parcel->holds.list.slips[i], i);
	}
	/* The first of its list is missing sometimes, and still counted. */
	if (kind == 4) { parcel->kind = 3; parcel->holds.list.count = 3; parcel->holds.list.slips = 0; }
	if (kind) {
		int lines = kind == 4 ? -2 : kind, line = kind == 4 ? -5 : 5;
		parcel->stamp = (v_stamp_t) { lines, { line, 0 }, { malloc(5 * kind), malloc(16) } };
		for (int i = 0; i < 5 * kind; i++) parcel->stamp.bytes[0][i] = 0xab;
		for (int i = 0; i < 16; i++) parcel->stamp.bytes[1][i] = 0xcd;
	}
}
int v_film_long(const long long lengths[2]) { return lengths[0] * 2 + lengths[1]; }

struct v_drawer { v_bool_t is_empty; };
struct v_locker { unsigned mark; v_bool_t is_empty; v_drawer_t drawer; void (*destruction_callback)(void); };
static v_locker_t *check_locker(v_locker_t *locker)
{
	if (!locker || locker->mark != BOX) fail("no locker, or one that was freed");
	if (locker->is_empty) fail("a locker that was emptied");
	return locker;
}
static v_drawer_t *check_drawer(v_drawer_t *drawer)
{
	if (drawer->is_empty) fail("a drawer that was emptied");
	return drawer;
}
v_locker_t *v_locker_create(void)
{
	v_locker_t *locker = malloc(sizeof *locker);
	*locker = (v_locker_t) { BOX };
	alive++;
	return locker;
}
void v_locker_destroy(v_locker_t *locker)
{
	if (locker->mark != BOX) fail("no locker, or one that was freed");
	if (locker->destruction_callback) locker->destruction_callback();
	locker->mark = DEAD;
	alive--;
#ifdef REUSE
	free(locker);
#endif
}
void v_locker_set_destruction_callback(v_locker_t *locker, void (*destruction_callback)(void)) { locker->destruction_callback = destruction_callback; }
v_drawer_t *v_locker_drawer(v_locker_t *locker) { return &locker->drawer; }
int v_drawer_look(v_drawer_t *drawer) { return check_drawer(drawer)->is_empty; }
void v_drawer_empty(v_drawer_t *drawer) { check_drawer(drawer)->is_empty = 1; }
int v_locker_look(v_locker_t *locker) { return check_locker(locker)->is_empty; }
void v_empty_two_lockers(v_box_t *unrelated_box, v_locker_t *first, v_locker_t *second)
{
	check_box(unrelated_box);
	check_locker(first)->is_empty = 1;
	check_locker(second)->is_empty = 1;
}

int v_sum_first_bytes_of_rows(const v_row_buffer_t *rows, int (*before_row_is_read)(int row))
{
	v_row_buffer_t before = *rows;
	unsigned sum_before = sum(rows->row_bytes, rows->byte_count);
	int total = 0;
	if (rows->row_count > rows->byte_count / 4096) fail("more rows than there is memory for");
	for (unsigned long long i = 0; i < before.row_count; i++) {
		before_row_is_read(i);
		if (rows->row_count != before.row_count || rows->byte_count != before.byte_count || rows->row_bytes != before.row_bytes) fail("the rows were replaced");
		total += rows->row_bytes[i * 4096];
	}
	if (sum(rows->row_bytes, rows->byte_count) != sum_before) fail("the rows changed");
	return total;
}

v_raster_result_t v_raster_make(v_raster_t *raster, v_bool_t returns_failure, v_bool_t is_too_large_to_copy)
{
	if (raster->cell_bytes || raster->unmeasured_memory) fail("a raster that still has memory");
	/* Lua can't copy 2 GiB. Nothing writes to them, so they take up no memory. */
	raster->raster_width = is_too_large_to_copy ? 65536 : 3;
	raster->raster_height = is_too_large_to_copy ? 32768 : 4;
	if (!(raster->cell_bytes = malloc((unsigned long) raster->raster_width * raster->raster_height))) fail("no memory for a raster");
	raster->unmeasured_memory = malloc(1);
	alive += 2;
	if (returns_failure) return V_RASTER_RESULT_FAILED;
	for (unsigned i = 0; !is_too_large_to_copy && i < 12; i++) raster->cell_bytes[i] = 'g';
	return V_RASTER_RESULT_MADE;
}

int v_append_to_report_output(const unsigned char *written_bytes, unsigned long written_size, const v_report_t *report)
{
	v_report_output_t *output = report->writer_data;
	if (output->output_bytes) fail("the output of a report was written before");
	output->output_bytes = malloc(written_size);
	output->output_size = written_size;
	for (unsigned long i = 0; i < written_size; i++) output->output_bytes[i] = written_bytes[i];
	alive++;
	return 1;
}
int v_report_write(const v_report_t *report, int (*before_writing)(void))
{
	v_report_t before = *report;
	before_writing();
	if (report->report_number != before.report_number || report->writer_function != before.writer_function || report->writer_data != before.writer_data) fail("a report changed while it was written");
	return report->writer_function((const unsigned char *) "report", 6, report);
}
int v_report_get_number(const v_report_t *report) { return report->report_number; }

static unsigned char *new_counted_bytes(unsigned long count)
{
	unsigned char *bytes = malloc(count + !count);
	for (unsigned long i = 0; i < count; i++) bytes[i] = i + 1;
	alive++;
	return bytes;
}
char *v_new_copy_of_text(const char *text)
{
	unsigned long length = __builtin_strlen(text);
	if (!length) return 0;
	char *copy = (char *) new_counted_bytes(length + 1);
	for (unsigned long i = 0; i <= length; i++) copy[i] = text[i];
	return copy;
}
unsigned char *v_new_bytes_with_length_output(unsigned count, unsigned long *length)
{
	if (!count) return 0;
	*length = count;
	return new_counted_bytes(count);
}
int v_write_new_bytes(unsigned count, unsigned char **bytes)
{
	if (!count) return -1;
	*bytes = new_counted_bytes(count);
	return count;
}
void v_write_new_bytes_and_length(unsigned count, unsigned char **bytes, unsigned long *length)
{
	if (!count) return;
	*bytes = new_counted_bytes(count);
	*length = count;
}
int v_fail_with_new_message(int fails, char **message)
{
	*message = fails ? v_new_copy_of_text("refused") : 0;
	return fails != 0;
}
char *v_take_next_word(const char **position)
{
	const char *start = *position;
	while (*start == ' ') start++;
	const char *end = start;
	while (*end && *end != ' ') end++;
	*position = end;
	if (end == start) return 0;
	char *word = (char *) new_counted_bytes(end - start + 1);
	for (long i = 0; i < end - start; i++) word[i] = start[i];
	word[end - start] = 0;
	return word;
}
int v_take_next_byte(const unsigned char **position, unsigned long *remaining)
{
	if (!*remaining) return -1;
	--*remaining;
	return *(*position)++;
}
int v_take_two_bytes(const unsigned char **position, int length)
{
	if (length < 2) return -1;
	int value = (*position)[0] * 256 + (*position)[1];
	*position += 2;
	return value;
}
void v_move_past_end(const char **position)
{
	*position += __builtin_strlen(*position) + 1;
}
