// Windows, as much of it as Lua needs and can't have from Windows itself: what calls a program back, what goes on using memory after a call has returned, and
// what is in UTF-16. It decides nothing. docs/windows.md
//
// Texts are UTF-8, in which also half of a pair of UTF-16 can stand alone, as in names of files. A path is that of lua/path.lua: "/C:/Users/me", or "/UNC/server/share", and without the first "/" is the same; one with a name that Windows can't have fails with
// ERROR_INVALID_NAME. What fails gives -(the code of GetLastError), or NULL, and then GetLastError has it. Nothing here waits, except where it says so.
// All of it belongs to one thread, the one that called first. Windows have a thread of their own in here.
#include <stddef.h>

typedef struct win_file win_file;
typedef struct win_list win_list;
typedef struct win_stream win_stream;
typedef struct win_listener win_listener;
typedef struct win_watch win_watch;
typedef struct win_container win_container;
typedef struct win_program win_program;
typedef struct win_window win_window;
typedef struct win_trashing win_trashing;
typedef struct win_sound win_sound;

// "win-1". Another number as soon as anything here changes.
const char *win_version(void);
// Writes what such a code means in words, as much of it as fits. Returns its length.
int win_message(int code, unsigned char *room, size_t size);

// Time and this process ---------------------------------------------------------------------------

// Milliseconds from an unknown beginning, and seconds since 1970.
double win_now_ms(void);
double win_unix_time(void);
// Bytes that nobody can guess.
int win_random(unsigned char *room, size_t size);
int win_process_id(void);
// Whether there is such a process: 1 or 0.
int win_is_alive(int process);
// Writes a text about this process or the computer, as much of it as fits. Returns its length. what: WIN_DIRECTORY and so on.
int win_about(int what, unsigned char *room, size_t size);
#define WIN_DIRECTORY 0 // the working directory
#define WIN_PROGRAM 1 // the file that this process runs
#define WIN_LOCAL_DATA 2 // where programs keep what is theirs on this computer (FOLDERID_LocalAppData)
#define WIN_HOME 3 // FOLDERID_Profile
#define WIN_FONTS 4 // FOLDERID_Fonts
#define WIN_LANGUAGE 5 // such as "de-DE"
#define WIN_TEMPORARY 6
#define WIN_CERTIFICATES 8 // whom this user trusts to say who a server is, in PEM
#define WIN_SHARED_DATA 9 // where programs keep what goes along with this user to other computers (FOLDERID_RoamingAppData)
#define WIN_ZONE 7 // how clocks change here, as POSIX writes it, with "<" and ">" around names
// Takes a name for this user. 1: nobody had it, 0: somebody has. It's free again when this process ends. Whoever takes it after that wakes this process: win_was_called.
int win_only_one(const char *name);
// Whether somebody has called for the one that is there, since this was asked last.
int win_was_called(void);
// Whether programs are to be dark: 1 or 0. After the first call, a change of it wakes this process.
int win_is_dark(void);

// Files -------------------------------------------------------------------------------------------

win_file *win_open(const char *path, int how);
#define WIN_READ 0
#define WIN_CREATE 1 // to read and write; fails if there is something
#define WIN_HOLD 2 // a file, a folder or a link, whose name and that of all folders around it stay until it's closed
#define WIN_HOLD_TARGET 3 // the same with what a link leads to
// A new one without a name that anybody knows, which is gone once it's closed.
win_file *win_open_passing(void);
// What a program has written about a file: a stream of its own beside the content (NTFS). name: "" for a list of all, which is only read: names, each with a zero after it.
win_file *win_open_note(const char *path, const char *name, int how);
void win_close(win_file *file);
long long win_size(win_file *file);
// Returns how many bytes, fewer only at the end.
int win_read(win_file *file, unsigned char *room, size_t size);
int win_write(win_file *file, const unsigned char *bytes, size_t length);
int win_seek(win_file *file, long long at);
// Waits until the disk has it.
int win_sync(win_file *file);
// about: WIN_ABOUT numbers: kind (WIN_FILE and so on), whether it can be written, size, when it changed (seconds since 1970, and nanoseconds), the number of its disk, its own number
// (the low 32 bits and the high ones), how many names it has, when anything about it changed (as before), when it was made (as before), whether Windows encrypts it by itself, with a key of its user's, whether it's marked as hidden. follows: whether a link leads on
int win_look(const char *path, int follows, double *about);
// The same of what is open.
int win_look_open(win_file *file, double *about);
#define WIN_ABOUT 15
#define WIN_FILE 0
#define WIN_FOLDER 1
#define WIN_LINK 2
#define WIN_OTHER 3
// What is in a folder; in "/", the drives.
win_list *win_list_open(const char *path);
void win_list_close(win_list *list);
// Writes whole entries, as many as fit: a byte with the kind, the name and a zero. Returns how many bytes, 0 after the last.
int win_list_next(win_list *list, unsigned char *room, size_t size);
// Does something with one or two names, and waits for the disk. from: "" where there's only one
int win_do(int what, const char *from, const char *to);
#define WIN_MAKE_FOLDER 0
#define WIN_REMOVE_FOLDER 1
#define WIN_REMOVE 2
#define WIN_RENAME 3 // what is called `to` is gone then
#define WIN_RENAME_TO_FREE 4
#define WIN_ADD_NAME 5
#define WIN_LINK_TO 6 // from: as a path of Windows, absolute or not
#define WIN_REMOVE_NOTE 7 // from: the name of the note
#define WIN_FREEZE 8 // nobody can write it until WIN_THAW
#define WIN_THAW 9
#define WIN_MAKE_OWN_FOLDER 10 // only this user, and who administers the computer, can look into it
// Whether Windows offers this program of ours, a path, to this user to open files with; and to offer it, by this title, for files with these endings (without dots, spaces between them), or no longer. Nobody needs more rights for it.
int win_is_open_with(const char *program);
int win_open_with(const char *program, const char *title, const char *endings, int is_on);
// Whether this user may write into it, by its rights and as it's marked: 1 or 0. Whether another program has it now makes no difference
int win_can_write(const char *path);
// Puts something into the Recycle Bin, which goes on by itself. Fails if Windows could only delete it for good.
win_trashing *win_trash(const char *path);
// WIN_NOT_YET, or writes where it is now, and returns the length.
int win_trash_result(win_trashing *trashing, unsigned char *room, size_t size);
void win_trash_close(win_trashing *trashing);
// Writes where a link leads, as it's written, or where a path really is. Returns the length, which is larger than size if it doesn't fit.
int win_read_link(const char *path, unsigned char *room, size_t size);
int win_real_path(const char *path, unsigned char *room, size_t size);
// A path as people here write it, and the other way around, from the working directory.
int win_shown(const char *path, unsigned char *room, size_t size);
int win_written(const char *text, unsigned char *room, size_t size);

// Waiting -----------------------------------------------------------------------------------------

// Waits until something happened to anything below, at most so long (-1: without an end). Returns whether something did.
int win_wait(int most_ms);

// A connection, or a pipe to a program. What was taken from it or given to it goes on by itself.
#define WIN_NOT_YET (-1) // nothing has come, or there is no room; win_wait says when to ask again. No code of Windows is 1 here
// Returns how many bytes, 0 at the end, or WIN_NOT_YET.
int win_stream_read(win_stream *stream, unsigned char *room, size_t size);
// Returns how many bytes it has taken, at least 1, or WIN_NOT_YET.
int win_stream_write(win_stream *stream, const unsigned char *bytes, size_t length);
// Whether win_stream_read or win_stream_write has another answer than WIN_NOT_YET: 1 to read, 2 to write, 3 both. How many bytes the other side hasn't taken yet.
int win_stream_is_ready(win_stream *stream);
int win_stream_waiting(win_stream *stream);
// The other side hears that this was all, once it has it.
int win_stream_finish(win_stream *stream);
void win_stream_close(win_stream *stream);

// Connects to a name or an address. Until that is done, or has failed, there's nothing to read or write.
win_stream *win_connect(const char *host, int port);
// Whether it is connected: 1, or 0 for not yet.
int win_is_connected(win_stream *stream);
// Takes connections from this computer alone. port 0: any that is free. NULL if it can't.
win_listener *win_listen(int port);
int win_listener_port(win_listener *listener);
win_stream *win_accept(win_listener *listener);
void win_listener_close(win_listener *listener);

// What happens in a folder, or, with is_deep, anywhere below it.
win_watch *win_watch_folder(const char *path, int is_deep);
// Writes the names of what changed, with "/" between them and a zero after each. Returns how many bytes, 0 if nothing did. If too much happened at once, it's a zero alone.
int win_watch_next(win_watch *watch, unsigned char *room, size_t size);
void win_watch_close(win_watch *watch);

// Programs ----------------------------------------------------------------------------------------

// What shuts programs in: an AppContainer, which gets at no file, no other program and no network but what it's given. name: a new one for each: "pdog." or "pdog.reads.", and 32 hexadecimal digits
// notes: a folder of our own that is there, where it's written down as long as there is one, or "" for nowhere. If this process ends without win_unshut, win_clear_shut finds there what is left.
win_container *win_shut(const char *name, int has_network, const char *notes);
// Lets it at a file or a folder, which is noted in the access list of that and taken away by win_unshut.
int win_let_at(win_container *container, const char *path, int can_write);
void win_unshut(win_container *container);
// path: a file in such a folder. Takes away what that container was given, and the container, and the file last. Fails with ERROR_SHARING_VIOLATION (32) while its process still runs.
int win_clear_shut(const char *path);

// One for win_start_locked: without anything that containers are given by themselves, but with the right to what win_let_ours_read was called for.
win_container *win_shut_tight(const char *name, const char *notes);
// Lets all of those read this folder of our own, for good. Does nothing if they may already.
int win_let_ours_read(const char *path);
// Starts a program of ours that uses tools/shut.c, to read what strangers made. It has no standard streams, no environment, can start nothing and use nothing that belongs to
// windows. film: the file that it can read, or NULL. most_bytes: of memory. place_bytes: how much it can put where win_place_read reads it.
win_program *win_start_locked(const char *path, const char *line, const char *directory, win_container *container, win_file *film, double most_bytes, double place_bytes);
// All of these bytes, or it fails.
int win_place_read(win_program *program, long long at, unsigned char *room, size_t size);
// For how long it has calculated (ms), and how many bytes it has read. Also once it has ended.
int win_program_spent(win_program *program, double *about);
#define WIN_SPENT 2
// Starts a program with standard input, output and error output as pipes. line: its whole command line. environment: "NAME=value" and a zero for each, or nothing for that of this process.
// container: or NULL. most_bytes: how much memory all of it may have, 0 for any. It and all that it starts end with win_end, or with this process.
// Fails with ERROR_ACCESS_DISABLED_BY_POLICY if it was to be shut in and Windows started it without that: then it has run nothing.
win_program *win_start(const char *path, const char *line, const char *directory, const unsigned char *environment, size_t length, win_container *container, double most_bytes, int pipes);
#define WIN_USUAL_PIPES 0
#define WIN_PIPES_3_AND_4 1 // its input and output are the descriptors 3 and 4 of C, and its standard ones lead nowhere
#define WIN_PIPES_FOR_US 2 // for win_parent, in a program of ours
// In a program that was started so: 0 its input, 1 its output.
win_stream *win_parent(int which);
// which: 0 its input, 1 its output, 2 its error output. Of win_start_locked, 0 is both. Each can be taken once. NULL if it was
win_stream *win_program_stream(win_program *program, int which);
int win_program_id(win_program *program);
// What it returned, or -1 as long as it runs.
long long win_program_result(win_program *program);
// Asks what it shows to close: whether anything was asked.
int win_ask_to_end(win_program *program);
void win_end(win_program *program);
void win_program_close(win_program *program);

// Windows -----------------------------------------------------------------------------------------

// Positions and sizes are in pixels of the screen, from the top-left of the first one, and without a title bar and borders of Windows'. A window isn't seen until win_window_present.
// looks: any of these together. above: what it always lies over and is closed with, or NULL
win_window *win_window_open(int looks, win_window *above, const char *title);
#define WIN_FRAMED 1 // Windows draws a title bar and borders
#define WIN_CLEAR 2 // what is behind shows where the picture isn't opaque
#define WIN_POPUP 4 // the taskbar doesn't have it, and a press on it doesn't give it the keyboard
#define WIN_PINNED 8 // the taskbar doesn't have it
#define WIN_TOPMOST 16
#define WIN_BOTTOM 32
#define WIN_THROUGH 64 // the pointer doesn't see it
#define WIN_FINGERS 128 // says what fingers do, instead of making a pointer of them
#define WIN_NO_KEYBOARD 256
void win_window_close(win_window *window);
// The number that events have for it.
int win_window_number(win_window *window);
int win_window_name(win_window *window, const char *title);
int win_window_put(win_window *window, int x, int y, int w, int h);
int win_window_least(win_window *window, int w, int h);
// While an edge of it is pulled, it stays so many times as wide as it's high; 0: as it's pulled.
int win_window_shape(win_window *window, double shape);
// Of one with WIN_CLEAR: only there it's a part of it for the pointer and what is dropped, also where nothing is seen; elsewhere they go through what is wholly clear, to whatever is behind.
// places: four numbers for each: its left and upper edge, width and height. is_everywhere: then they don't count.
int win_window_takes(win_window *window, const double *places, size_t count, int is_everywhere);
// How much at its edges isn't a part of it for the pointer.
int win_window_margin(win_window *window, int left, int top, int right, int bottom);
// about: WIN_WINDOW_ABOUT numbers: x, y, w, h; the same with a title bar and borders; device pixels for each logical one; 1 if it's minimized, 2 if it's as large as the screen, or 0
int win_window_about(win_window *window, double *about);
#define WIN_WINDOW_ABOUT 10
// Draws a part of a picture that is as large as the window: rows of w pixels, 0xAARRGGBB, multiplied with their alpha. count: w * h
int win_window_draw(win_window *window, const unsigned int *pixels, size_t count, int w, int h, int x0, int y0, int x1, int y1);
// Shows what was drawn, and the window itself if it wasn't seen yet. WIN_FRAME says when the screen can take the next picture.
int win_window_present(win_window *window);
// Of one with WIN_CLEAR: with the next picture that is presented it lies there, both at the same moment.
int win_window_shift(win_window *window, int x, int y);
// Where the windows of all programs are that can be seen, from front to back, but no popups of this one and not the desktop: WIN_STAND numbers for each: its number if it's of this program, or 0; x, y, w and h.
// Returns how many there are. Writes as many as fit.
int win_stands(double *numbers, size_t count);
#define WIN_STAND 5
// In front of the others, if Windows lets this program do that now, or else the taskbar points at it. One that is minimized comes back.
int win_window_take_keyboard(win_window *window);
// The virtual desktop that it's on, as a text that stays the same for that desktop, also after the computer was started again. Returns its length, or fails, such as while Windows hasn't noticed the window yet.
int win_window_desktop(win_window *window, unsigned char *room, size_t size);
// Puts it there; the desktop that is shown stays. Fails if that desktop is gone.
int win_window_to_desktop(win_window *window, const char *desktop);
// Whether that desktop is shown now; also if nobody knows.
int win_window_is_on_desktop(win_window *window);
// Which one that is, as Windows numbers them for people, from 1; 0 if that can't be found out.
int win_desktop_number(const char *desktop);
// Before it's shown the first time: for Windows it's there then, but nobody sees it. is_hidden 0: it's seen, and in front if its desktop is shown.
int win_window_hide(win_window *window, int is_hidden);
// The pointer, whose button is pressed, moves it, or an edge. edge: 0 to move, or 1 left, 2 right, 3 top, 4 top-left, 5 top-right, 6 bottom, 7 bottom-left, 8 bottom-right
int win_window_grab(win_window *window, int edge);
// Makes it as large as the screen has room, or as it was before.
int win_window_fill(win_window *window, int is_full);
// Shows what Windows lets one do with any window there, in the window.
int win_window_menu(win_window *window, int x, int y);
int win_window_pointer(win_window *window, int shape);
#define WIN_POINTER_NONE 0
#define WIN_POINTER_ARROW 1
#define WIN_POINTER_HAND 2
#define WIN_POINTER_TEXT 3
#define WIN_POINTER_WAIT 4
#define WIN_POINTER_PROGRESS 5
#define WIN_POINTER_HELP 6
#define WIN_POINTER_CROSS 7
#define WIN_POINTER_MOVE 8
#define WIN_POINTER_NOT_ALLOWED 9
#define WIN_POINTER_UP_DOWN 10
#define WIN_POINTER_LEFT_RIGHT 11
#define WIN_POINTER_FALLING 12 // from the top-left to the bottom-right
#define WIN_POINTER_RISING 13
#define WIN_POINTER_SHAPES 14 // how many there are
// Whether an input method may take keys here, and where the caret is, that its list doesn't lie on it.
int win_window_typing(win_window *window, int is_on, int x, int y, int w, int h);
// Keeps the edge of the screen that it's on free, so thick: 1 left, 2 top, 3 right, 4 bottom, or 0 for no longer. place: WIN_PLACE numbers: the x, y, w and h that it gets there
int win_window_keep_free(win_window *window, int edge, int thickness, double *place);
#define WIN_PLACE 4
// Which are held now: 1 shift, 2 ctrl, 4 alt, 8 the Windows key.
int win_modifiers(void);
// The index-th screen from 0: WIN_SCREEN numbers: x, y, w, h; the same without what bars keep free; device pixels for each logical one; whether it's the first one. Returns the length of its name, or 0 if there is none. After the name and a line break comes what Windows calls the monitor itself, which tells the same model apart by where it's connected; nothing if there is none.
int win_screen(int index, double *about, unsigned char *room, size_t size);
#define WIN_SCREEN 10

// What happened to windows. Writes WIN_EVENT numbers: kind, window, milliseconds (from an unknown beginning, 0 again after 2^32), modifiers, and up to six of its own; and its text into room.
// Returns 0 if there is nothing, or else 1 + the length of the text. If that is more than 1 + size, it's still there.
int win_next_event(double *event, unsigned char *room, size_t size);
int win_has_event(void);
#define WIN_EVENT 10
#define WIN_SIZED 1 // w, h, as win_window_about's last number
#define WIN_SCALED 2 // device pixels for each logical one
#define WIN_FRAME 3
#define WIN_CLOSED 4 // somebody asks for it
#define WIN_FOCUSED 5 // 1: it has the keyboard now, 0: not any more
#define WIN_MOVED 6 // the pointer: x, y in the window; two that count nothing; where the window was then
#define WIN_LEFT 7
#define WIN_BUTTON 8 // x, y, button (1 left, 2 middle, 3 right), whether it's down; where the window was then
#define WIN_WHEEL 9 // x, y, steps to the right, steps down; where the window was then
#define WIN_FINGER 10 // x, y, which, 0 down, 1 move, 2 up, 3 gone
#define WIN_KEY 11 // its virtual key code, or 0; what it types without others, as a number of Unicode, or 0; whether it repeats. The text is what it types
#define WIN_IME 12 // how many bytes of the text are done, or -1; how many after these aren't, or -1; in the latter, where the caret is, or -1, and from where to where it's being chosen
#define WIN_PLACES 13 // for all windows: screens or bars changed
#define WIN_PRESSED_ELSEWHERE 14 // on its title bar, or in another program
#define WIN_DRAGGED_OVER 15 // x, y, 0 enters, 1 moves, 2 leaves, 3 is let go; whether it's from here. The text: "13 15 " and so on, the formats that it comes in
#define WIN_ASKED 16 // somebody wants what is offered: a number for win_answer, the format, 0 of the clipboard, 1 of what is dragged
#define WIN_DRAG_ENDED 17 // whether somebody took it
#define WIN_GIVEN 18 // the number that win_ask gave, and how many bytes there are, or -1
#define WIN_OFFER_GONE 19 // another program has the clipboard now
#define WIN_WENT 20 // it lies elsewhere on the screen

// Sound -------------------------------------------------------------------------------------------

// What is played on the speaker that the person chose, with others. Samples are from -1 to 1, those of one moment beside each other; "frames" is how many moments. channels: 1, 2, 6 or 8.
// delay_ms: how much is on its way at most, besides some 20 ms of Windows'. win_wait ends when it's open, and when there's room after win_sound_has_room said that there is none
win_sound *win_sound_open(int channels, double delay_ms);
// frames a second; the frames that there's room for; those that aren't heard yet; whether that is all of them; how many of silence were heard since the last time as nothing was written.
// Fails with WIN_NOT_YET until it's open, and with why once it's over, as when the speaker is gone or another one was chosen
int win_sound_about(win_sound *sound, double *about);
#define WIN_SOUND_ABOUT 5
// Whether there's room for more than 10 ms, or it's over
int win_sound_has_room(win_sound *sound);
// Returns how many frames it took
int win_sound_write(win_sound *sound, const float *samples, size_t count);
// That was all for now, so silence after it is as it should be
int win_sound_rest(win_sound *sound);
void win_sound_close(win_sound *sound);

// The clipboard, and what is dragged --------------------------------------------------------------

// Formats are numbers of Windows, or have a name, for which there is a number until the computer is turned off.
int win_format(const char *name);
int win_format_name(int format, unsigned char *room, size_t size);
// Offers these on the clipboard; none: nothing is there any more. Fails while another program is at it
int win_offer(const double *formats, size_t count);
// Writes the formats that are there. Returns how many, also if they don't fit
int win_offered(double *formats, size_t count);
// What was asked for with WIN_ASKED. is_there: 0 if it can't be had after all
int win_answer(int ask, const unsigned char *bytes, size_t length, int is_there);
// Puts it there at once, so that it stays when this process ends. Only while its own offer is there
int win_leave(int format, const unsigned char *bytes, size_t length);
// Asks for what is on the clipboard, or, with is_dragged, over a window. Returns a number; WIN_GIVEN says when it's there
int win_ask(int format, int is_dragged);
// Writes it, whole, and then it's gone. Returns its length
int win_take(int given, unsigned char *room, size_t size);
// Whether what is dragged would be taken here. After WIN_DRAGGED_OVER said that it's let go, win_drag_done has to follow: the other program waits for that, but not for long
int win_drag_take(int would);
int win_drag_done(void);
// The pointer, whose button is pressed in a window of ours, takes that along. along: a window that goes with it, or NULL
int win_drag(const double *formats, size_t count, win_window *along);

// The icon in the notification area, of which there is one for this process --------------------------------------------------

// Adds it, or gives it another picture and title. bytes: side * side pixels, each blue, green, red and alpha, not multiplied by it, from the top left. If the taskbar starts anew, the icon is added again by itself
int win_tray_show(const unsigned char *bytes, size_t length, int side, const char *title);
void win_tray_remove(void);
// What the person did with it since this was asked last, the oldest first; WIN_TRAY_NOTHING when that was all. What happens ends win_wait
int win_tray_next(void);
#define WIN_TRAY_NOTHING 0
#define WIN_TRAY_PRESSED 1
#define WIN_TRAY_MENU 2 // the menu is wanted: win_tray_menu shows it
#define WIN_TRAY_CHOSEN 16 // this and more: the item of the menu, counted from 0
// Shows a menu where the person asked for it. items: each followed by a line break; an empty one is a line between two others, and is counted, too
int win_tray_menu(const char *items);

// Hiding a window completely --------------------------------------------------------------------------------

// Off the screen and out of the task bar until is_hidden is 0, also if it wasn't shown yet. Its size, place and state stay.
int win_window_set_hidden_by_program(win_window *window, int is_hidden);
