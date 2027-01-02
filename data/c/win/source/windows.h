// What windows.c and passing.c share: both run on the thread of the windows.
#include <windowsx.h>
#include <ole2.h>
#include <imm.h>
#include <dwmapi.h>
#include <shellapi.h>
#include <shlobj.h>

struct win_window {
	struct win_window *next;
	HWND hwnd;
	int number, looks, w, h, least_w, least_h;
	RECT margin;
	double shape;
	HCURSOR pointer;
	// The picture that is shown. Lua's thread writes it, so both hold the lock for it.
	CRITICAL_SECTION lock;
	HDC picture;
	HBITMAP bitmap;
	HGDIOBJ before;
	unsigned int *pixels;
	int picture_w, picture_h;
	// As win_window_takes was told; under the lock, too.
	double *taken;
	size_t taken_count;
	bool is_taken_partly;
	// Where it goes with the next picture. is_ahead: what is drawn isn't to be seen before that. Under the lock.
	POINT goes_to;
	bool goes, is_ahead;
	bool is_shown, is_hidden, is_hidden_by_program, is_tracked, is_typing, is_bar, wants_frame;
	int buttons;
	HIMC typing;
	wchar_t half; // the first half of a pair that came alone
	IDropTarget target;
};

// Runs it on the thread of the windows, which it starts if it has to, and waits for that. Returns what it returns, or -(a code).
int own_there(int (*what)(void *), void *with);
bool own_start_windows(void);
// Runs it there some time.
bool own_there_later(UINT message, WPARAM with, LPARAM with_too);
// For a wait on that thread: goes on doing what others ask it for until the event is set. false after most_ms
bool own_wait_there(HANDLE event, DWORD most_ms);
// numbers: six. text: or NULL; it takes it
void own_say(int kind, win_window *window, const double *numbers, char *text);
extern HWND own_desk;
#define OWN_CALL (WM_APP + 1) // to own_desk: wparam: the function, lparam: its argument
#define OWN_SHOWN (WM_APP + 2) // to a window
#define OWN_BAR (WM_APP + 3) // of bars, as SHAppBarMessage tells it
#define OWN_ASK (WM_APP + 4) // to own_desk: wparam: what for, lparam: the format, and 1 << 16 if it's dragged
#define OWN_DRAG (WM_APP + 5) // to own_desk: lparam: what to drag
#define OWN_MENU (WM_APP + 6) // to a window: lparam: where, in it
#define OWN_AGAIN (WM_APP + 7) // to a window: its picture is another one, but not by a drawing
// Whether a message to own_desk was one of passing.c's.
bool own_desk_passing(UINT message, WPARAM wparam, LPARAM lparam);
extern IDropTargetVtbl own_target;
// A window that is about to be closed.
void own_forget(win_window *window);
