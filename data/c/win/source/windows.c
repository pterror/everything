// Windows and what happens to them. They have a thread of their own, as Windows runs loops of its own while one is moved or something is dragged, in which Lua would stand still.
#include "own.h"
#include "windows.h"

typedef struct event {
	struct event *next;
	double numbers[WIN_EVENT];
	char *text;
} event;

HWND own_desk;
static HANDLE wants_frames;
static CRITICAL_SECTION events_lock;
static event *first_event, **last_event = &first_event;
// Only used on the thread of the windows.
static win_window *windows;
static int last_number;
static HCURSOR pointers[WIN_POINTER_SHAPES];

// Events ------------------------------------------------------------------------------------------

static int held(void)
{
	return (GetKeyState(VK_SHIFT) < 0) | (GetKeyState(VK_CONTROL) < 0) << 1 | (GetKeyState(VK_MENU) < 0) << 2 | (GetKeyState(VK_LWIN) < 0 || GetKeyState(VK_RWIN) < 0) << 3;
}

static void say(int kind, win_window *window, int modifiers, const double *numbers, char *text)
{
	event *one = calloc(1, sizeof *one);
	if (!one) {
		free(text);
		return;
	}
	one->numbers[0] = kind;
	one->numbers[1] = window ? window->number : 0;
	one->numbers[2] = (DWORD)GetMessageTime();
	one->numbers[3] = modifiers;
	if (numbers)
		memcpy(one->numbers + 4, numbers, 6 * sizeof *numbers);
	one->text = text;
	EnterCriticalSection(&events_lock);
	bool is_first = !first_event;
	*last_event = one;
	last_event = &one->next;
	LeaveCriticalSection(&events_lock);
	if (is_first)
		own_wake(NULL);
}

void own_say(int kind, win_window *window, const double *numbers, char *text)
{
	say(kind, window, held(), numbers, text);
}

GIVEN int win_has_event(void)
{
	if (!own_desk)
		return 0;
	EnterCriticalSection(&events_lock);
	int has = first_event != NULL;
	LeaveCriticalSection(&events_lock);
	return has;
}

GIVEN int win_next_event(double *numbers, unsigned char *room, size_t size)
{
	if (!own_desk)
		return 0;
	EnterCriticalSection(&events_lock);
	event *one = first_event;
	size_t length = one && one->text ? strlen(one->text) : 0;
	bool fits = one && length <= size;
	if (fits) {
		first_event = one->next;
		if (!first_event)
			last_event = &first_event;
	}
	LeaveCriticalSection(&events_lock);
	if (!one)
		return 0;
	if (fits) {
		memcpy(numbers, one->numbers, sizeof one->numbers);
		if (length)
			memcpy(room, one->text, length);
		free(one->text);
		free(one);
	}
	return 1 + (int)length;
}

// Pictures ----------------------------------------------------------------------------------------

// Shows what the picture is, on the thread of the windows.
static void paint(win_window *window)
{
	EnterCriticalSection(&window->lock);
	RECT inner;
	GetClientRect(window->hwnd, &inner);
	if (window->looks & WIN_CLEAR) {
		SIZE size = { window->picture_w, window->picture_h };
		POINT from = { 0, 0 };
		BLENDFUNCTION blend = { AC_SRC_OVER, 0, 255, AC_SRC_ALPHA };
		if (window->picture && size.cx == inner.right && size.cy == inner.bottom)
			UpdateLayeredWindow(window->hwnd, NULL, window->goes ? &window->goes_to : NULL, &size, window->picture, &from, 0, &blend, ULW_ALPHA);
		window->goes = window->is_ahead = false;
	} else {
		PAINTSTRUCT ps;
		HDC to = BeginPaint(window->hwnd, &ps);
		int w = window->picture ? window->picture_w : 0, h = window->picture ? window->picture_h : 0;
		if (w)
			BitBlt(to, 0, 0, w, h, window->picture, 0, 0, SRCCOPY);
		// While it's made larger, until the next picture.
		RECT right = { w, 0, inner.right, inner.bottom }, below = { 0, h, w, inner.bottom };
		if (inner.right > w)
			FillRect(to, &right, GetSysColorBrush(COLOR_WINDOW));
		if (inner.bottom > h)
			FillRect(to, &below, GetSysColorBrush(COLOR_WINDOW));
		EndPaint(window->hwnd, &ps);
	}
	LeaveCriticalSection(&window->lock);
}

// Windows sends the pointer to what is behind where the alpha of a layered window is 0, and only there. So what is a part of it gets one that nobody sees.
static void mark_taken(win_window *window, RECT area, bool is_taken)
{
	for (int y = area.top; y < area.bottom; y++) {
		unsigned int *row = window->pixels + (size_t)y * window->picture_w;
		for (int x = area.left; x < area.right; x++)
			if (!(row[x] & 0xFEFFFFFF))
				row[x] = is_taken ? 0x01000000 : 0;
	}
}

static void mark(win_window *window, RECT area)
{
	if (!(window->looks & WIN_CLEAR) || (window->looks & WIN_THROUGH))
		return;
	RECT own = { window->margin.left, window->margin.top, window->picture_w - window->margin.right, window->picture_h - window->margin.bottom };
	mark_taken(window, area, false);
	if (!window->is_taken_partly && IntersectRect(&own, &own, &area))
		mark_taken(window, own, true);
	for (size_t at = 0; window->is_taken_partly && at + 4 <= window->taken_count; at += 4) {
		const double *one = window->taken + at;
		RECT there = { (int)one[0], (int)one[1], (int)(one[0] + one[2]), (int)(one[1] + one[3]) }, both;
		if (IntersectRect(&both, &there, &area))
			mark_taken(window, both, true);
	}
}

GIVEN int win_window_takes(win_window *window, const double *places, size_t count, int is_everywhere)
{
	double *own = malloc(count * sizeof *own + 1);
	if (!own) {
		SetLastError(ERROR_NOT_ENOUGH_MEMORY);
		return own_failure();
	}
	memcpy(own, places, count * sizeof *own);
	EnterCriticalSection(&window->lock);
	free(window->taken);
	window->taken = own, window->taken_count = count, window->is_taken_partly = !is_everywhere;
	if (window->picture) {
		GdiFlush();
		mark(window, (RECT){ 0, 0, window->picture_w, window->picture_h });
	}
	LeaveCriticalSection(&window->lock);
	if (window->hwnd)
		PostMessageW(window->hwnd, OWN_AGAIN, 0, 0);
	return 0;
}

GIVEN int win_window_draw(win_window *window, const unsigned int *pixels, size_t count, int w, int h, int x0, int y0, int x1, int y1)
{
	if (w < 1 || h < 1 || (size_t)w * (size_t)h != count || x0 < 0 || y0 < 0 || x1 > w || y1 > h) {
		SetLastError(ERROR_INVALID_PARAMETER);
		return own_failure();
	}
	EnterCriticalSection(&window->lock);
	if (!window->picture || window->picture_w != w || window->picture_h != h) {
		BITMAPINFO info = { { sizeof info.bmiHeader, w, -h, 1, 32, BI_RGB, 0, 0, 0, 0, 0 }, { { 0 } } };
		void *new_pixels = NULL;
		HBITMAP bitmap = CreateDIBSection(NULL, &info, DIB_RGB_COLORS, &new_pixels, NULL, 0);
		HDC picture = window->picture ? window->picture : CreateCompatibleDC(NULL);
		if (!bitmap || !picture) {
			if (bitmap)
				DeleteObject(bitmap);
			LeaveCriticalSection(&window->lock);
			SetLastError(ERROR_NOT_ENOUGH_MEMORY);
			return own_failure();
		}
		HGDIOBJ old = SelectObject(picture, bitmap);
		if (window->bitmap)
			DeleteObject(window->bitmap);
		else
			window->before = old;
		window->picture = picture, window->bitmap = bitmap, window->pixels = new_pixels, window->picture_w = w, window->picture_h = h;
		x0 = y0 = 0, x1 = w, y1 = h;
	}
	// Windows may still be drawing from it.
	GdiFlush();
	for (int y = y0; y < y1 && x0 < x1; y++)
		memcpy(window->pixels + (size_t)y * w + x0, pixels + (size_t)y * w + x0, (size_t)(x1 - x0) * sizeof *pixels);
	mark(window, (RECT){ x0, y0, x1, y1 });
	LeaveCriticalSection(&window->lock);
	return 0;
}

GIVEN int win_window_shift(win_window *window, int x, int y)
{
	EnterCriticalSection(&window->lock);
	window->goes_to = (POINT){ x, y }, window->goes = window->is_ahead = true;
	LeaveCriticalSection(&window->lock);
	return 0;
}

GIVEN int win_window_present(win_window *window)
{
	return window->hwnd && PostMessageW(window->hwnd, OWN_SHOWN, 0, 0) ? 0 : own_failure();
}

// Tells each window that wants it that the screen has taken the last picture. DwmFlush waits for that; where it doesn't, as on a computer without a screen, it's the time that paces.
static DWORD WINAPI pace(void *nothing)
{
	(void)nothing;
	double last = 0;
	for (;;) {
		WaitForSingleObject(wants_frames, INFINITE);
		DwmFlush();
		DEVMODEW mode = { .dmSize = sizeof mode };
		double each = EnumDisplaySettingsW(NULL, ENUM_CURRENT_SETTINGS, &mode) && mode.dmDisplayFrequency > 1 ? 1000.0 / mode.dmDisplayFrequency : 1000.0 / 60;
		double left = last + each - win_now_ms();
		// Half of a frame is what may be between two that DwmFlush paced itself.
		if (left > each / 2)
			Sleep((DWORD)(left + 0.5));
		last = win_now_ms();
		PostMessageW(own_desk, OWN_SHOWN, 0, 0);
	}
	return 0;
}

static void say_frames(void)
{
	for (win_window *one = windows; one; one = one->next)
		// One that nobody sees gets none until it's seen again.
		if (one->wants_frame && one->hwnd && !IsIconic(one->hwnd) && !one->is_hidden_by_program) {
			one->wants_frame = false;
			own_say(WIN_FRAME, one, NULL, NULL);
		}
}

// Input -------------------------------------------------------------------------------------------

static void say_pointer(win_window *window, int kind, int x, int y, double a, double b)
{
	// The window may have gone since: with the place that belongs to the message, it's known where the pointer was on the screen.
	DWORD at = GetMessagePos();
	double numbers[6] = { x, y, a, b, GET_X_LPARAM(at) - x, GET_Y_LPARAM(at) - y };
	own_say(kind, window, numbers, NULL);
}

static void say_button(win_window *window, LPARAM where, int button, bool is_down)
{
	int bit = 1 << button;
	if (is_down) {
		if (!window->buttons)
			SetCapture(window->hwnd);
		window->buttons |= bit;
	} else {
		if (!(window->buttons & bit))
			return;
		window->buttons &= ~bit;
		if (!window->buttons)
			ReleaseCapture();
	}
	say_pointer(window, WIN_BUTTON, GET_X_LPARAM(where), GET_Y_LPARAM(where), button, is_down);
}

// What a key types with these held, as a text or a number of Unicode; nothing for one that waits for another. It changes nothing: bit 2, since Windows 10 1607
static int types(int key, LPARAM about, HKL layout, const BYTE *state, wchar_t *into)
{
	return ToUnicodeEx(key, (about >> 16) & 0xFF, state, into, 8, 4, layout);
}

static bool is_character(const wchar_t *text, int length)
{
	return length > 0 && text[0] >= 0x20 && !(text[0] >= 0x7F && text[0] < 0xA0);
}

static void say_key(win_window *window, UINT message, WPARAM key, LPARAM about)
{
	bool is_system = message == WM_SYSKEYDOWN;
	wchar_t text[17];
	int length = 0;
	MSG typed;
	// TranslateMessage has just put there what it types.
	while (length < 16 && PeekMessageW(&typed, window->hwnd, is_system ? WM_SYSCHAR : WM_CHAR, is_system ? WM_SYSDEADCHAR : WM_DEADCHAR, PM_REMOVE))
		if (typed.message == WM_CHAR || typed.message == WM_SYSCHAR)
			text[length++] = (wchar_t)typed.wParam;
	// A pair comes as two keys from whoever makes them up, such as a keyboard on the screen.
	if (length == 1 && text[0] >= 0xD800 && text[0] < 0xDC00) {
		window->half = text[0];
		return;
	}
	if (length == 1 && text[0] >= 0xDC00 && text[0] < 0xE000 && window->half) {
		text[1] = text[0], text[0] = window->half;
		length = 2;
	}
	window->half = 0;
	if (key == VK_PROCESSKEY || key == VK_SHIFT || key == VK_CONTROL || key == VK_MENU || key == VK_LWIN || key == VK_RWIN || key == VK_CAPITAL || key == VK_NUMLOCK || key == VK_SCROLL)
		return;
	HKL layout = GetKeyboardLayout(0);
	int modifiers = held();
	BYTE none[256] = { 0 }, now[256];
	wchar_t plain[8];
	double base = 0;
	if (key != VK_PACKET && is_character(plain, types((int)key, about, layout, none, plain)))
		base = plain[0];
	// A shortcut goes by what the key types in a layout with ASCII, if this one has none.
	if (base >= 0x7F && ((key >= 'A' && key <= 'Z') || (key >= '0' && key <= '9')))
		base = (double)key;
	bool is_typed = is_character(text, length);
	if (is_typed && (modifiers & 6) == 6)
		modifiers &= ~6; // AltGr
	else if (!is_typed && (modifiers & 2) && key != VK_PACKET && GetKeyboardState(now)) {
		now[VK_CONTROL] = now[VK_LCONTROL] = now[VK_RCONTROL] = 0;
		length = types((int)key, about, layout, now, text);
		is_typed = is_character(text, length);
	}
	double numbers[6] = { (double)key, base, about >> 30 & 1 };
	say(WIN_KEY, window, modifiers, numbers, is_typed ? own_text(text, length) : NULL);
}

// What came without a key of its own, such as from the panel with emoji.
static void say_character(win_window *window, wchar_t unit)
{
	wchar_t pair[2] = { window->half, unit };
	bool is_second = unit >= 0xDC00 && unit < 0xE000 && window->half;
	window->half = unit >= 0xD800 && unit < 0xDC00 ? unit : 0;
	if (!window->half && is_character(&unit, 1))
		own_say(WIN_KEY, window, NULL, is_second ? own_text(pair, 2) : own_text(&unit, 1));
}

static int bytes_of(const wchar_t *text, int length)
{
	char *bytes = own_text(text, length);
	int size = bytes ? (int)strlen(bytes) : 0;
	free(bytes);
	return size;
}

static wchar_t *composed(HIMC context, DWORD what, int *length)
{
	LONG size = ImmGetCompositionStringW(context, what, NULL, 0);
	*length = size > 0 ? size / (int)sizeof(wchar_t) : 0;
	wchar_t *text = calloc(*length + 1, sizeof *text);
	if (text && size > 0)
		ImmGetCompositionStringW(context, what, text, size);
	return text;
}

static void say_composed(win_window *window, LPARAM what)
{
	HIMC context = ImmGetContext(window->hwnd);
	if (!context)
		return;
	double numbers[6] = { -1, -1, -1, 0, 0 };
	char *done = NULL, *open = NULL;
	int length;
	if (what & GCS_RESULTSTR) {
		wchar_t *text = composed(context, GCS_RESULTSTR, &length);
		done = text ? own_text(text, length) : NULL;
		free(text);
	}
	wchar_t *text = composed(context, GCS_COMPSTR, &length);
	if (text && length) {
		open = own_text(text, length);
		int caret = ImmGetCompositionStringW(context, GCS_CURSORPOS, NULL, 0) & 0xFFFF;
		if (caret <= length)
			numbers[2] = bytes_of(text, caret);
		BYTE *kinds = calloc(length, 1);
		if (kinds && ImmGetCompositionStringW(context, GCS_COMPATTR, kinds, length) == length) {
			int from = 0;
			while (from < length && kinds[from] != ATTR_TARGET_CONVERTED && kinds[from] != ATTR_TARGET_NOTCONVERTED)
				from++;
			int to = from;
			while (to < length && (kinds[to] == ATTR_TARGET_CONVERTED || kinds[to] == ATTR_TARGET_NOTCONVERTED))
				to++;
			if (to > from)
				numbers[3] = bytes_of(text, from), numbers[4] = bytes_of(text, to);
		}
		free(kinds);
	}
	free(text);
	ImmReleaseContext(window->hwnd, context);
	size_t done_size = done ? strlen(done) : 0, open_size = open ? strlen(open) : 0;
	if (done)
		numbers[0] = (double)done_size;
	if (open)
		numbers[1] = (double)open_size;
	char *all = malloc(done_size + open_size + 1);
	if (all) {
		memcpy(all, done ? done : "", done_size);
		memcpy(all + done_size, open ? open : "", open_size + 1);
	}
	free(done);
	free(open);
	own_say(WIN_IME, window, numbers, all);
}

// Whether it was a finger, and one that is told of.
static bool say_finger(win_window *window, UINT message, WPARAM which, LPARAM where)
{
	POINTER_INPUT_TYPE kind;
	UINT32 id = GET_POINTERID_WPARAM(which);
	if (!(window->looks & WIN_FINGERS) || !GetPointerType(id, &kind) || kind != PT_TOUCH)
		return false;
	POINT at = { GET_X_LPARAM(where), GET_Y_LPARAM(where) };
	ScreenToClient(window->hwnd, &at);
	bool is_canceled = message == WM_POINTERCAPTURECHANGED || (which >> 16 & POINTER_MESSAGE_FLAG_CANCELED);
	double what = is_canceled ? 3 : message == WM_POINTERDOWN ? 0 : message == WM_POINTERUP ? 2 : 1;
	say_pointer(window, WIN_FINGER, at.x, at.y, id, what);
	return true;
}

// Windows themselves ------------------------------------------------------------------------------

static double scale_of(HWND hwnd)
{
	UINT dpi = GetDpiForWindow(hwnd);
	return (dpi ? dpi : 96) / 96.0;
}

static int state_of(HWND hwnd)
{
	return IsIconic(hwnd) ? 1 : IsZoomed(hwnd) ? 2 : 0;
}

// Between the size without and with a title bar and borders.
static void with_frame(win_window *window, RECT *rect)
{
	if (window->looks & WIN_FRAMED)
		AdjustWindowRectExForDpi(rect, (DWORD)GetWindowLongPtrW(window->hwnd, GWL_STYLE), FALSE, (DWORD)GetWindowLongPtrW(window->hwnd, GWL_EXSTYLE), GetDpiForWindow(window->hwnd));
}

static void say_size(win_window *window)
{
	RECT inner;
	GetClientRect(window->hwnd, &inner);
	int state = state_of(window->hwnd);
	if (state != 1 && (inner.right != window->w || inner.bottom != window->h) && inner.right > 0 && inner.bottom > 0) {
		window->w = inner.right, window->h = inner.bottom;
		double numbers[6] = { inner.right, inner.bottom, state };
		own_say(WIN_SIZED, window, numbers, NULL);
	}
	if (window->wants_frame && state != 1)
		ReleaseSemaphore(wants_frames, 1, NULL);
}

static LRESULT CALLBACK window_procedure(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
	win_window *window = (win_window *)GetWindowLongPtrW(hwnd, GWLP_USERDATA);
	if (message == WM_NCCREATE) {
		window = ((CREATESTRUCTW *)lparam)->lpCreateParams;
		window->hwnd = hwnd;
		SetWindowLongPtrW(hwnd, GWLP_USERDATA, (LONG_PTR)window);
	}
	if (!window)
		return DefWindowProcW(hwnd, message, wparam, lparam);
	switch (message) {
	case WM_NCDESTROY:
		window->hwnd = NULL;
		SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0);
		break;
	case WM_CLOSE:
		own_say(WIN_CLOSED, window, NULL, NULL);
		return 0;
	case WM_ERASEBKGND:
		return 1;
	case OWN_SHOWN:
		window->wants_frame = true;
		if (!window->is_shown && !window->is_hidden_by_program) {
			window->is_shown = true;
			bool is_quiet = window->is_hidden || (window->looks & (WIN_POPUP | WIN_THROUGH | WIN_NO_KEYBOARD));
			if (window->looks & WIN_CLEAR)
				paint(window);
			ShowWindow(hwnd, is_quiet ? SW_SHOWNOACTIVATE : SW_SHOWNORMAL);
			if (!is_quiet)
				SetForegroundWindow(hwnd);
		}
		if (window->looks & WIN_CLEAR)
			paint(window);
		else
			InvalidateRect(hwnd, NULL, FALSE);
		if (!IsIconic(hwnd) && !window->is_hidden_by_program)
			ReleaseSemaphore(wants_frames, 1, NULL);
		return 0;
	case OWN_AGAIN:
		if (window->is_shown && (window->looks & WIN_CLEAR) && !window->is_ahead)
			paint(window);
		return 0;
	case OWN_MENU: {
		HMENU menu = GetSystemMenu(hwnd, FALSE);
		POINT at = { GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam) };
		ClientToScreen(hwnd, &at);
		int state = state_of(hwnd);
		EnableMenuItem(menu, SC_RESTORE, state ? MF_ENABLED : MF_GRAYED);
		EnableMenuItem(menu, SC_MOVE, state ? MF_GRAYED : MF_ENABLED);
		EnableMenuItem(menu, SC_SIZE, state ? MF_GRAYED : MF_ENABLED);
		EnableMenuItem(menu, SC_MAXIMIZE, state == 2 ? MF_GRAYED : MF_ENABLED);
		int chosen = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, at.x, at.y, 0, hwnd, NULL);
		if (chosen)
			PostMessageW(hwnd, WM_SYSCOMMAND, chosen, 0);
		return 0;
	}
	case WM_PAINT:
		if (window->looks & WIN_CLEAR)
			break;
		paint(window);
		return 0;
	case WM_SIZE:
		say_size(window);
		return 0;
	case WM_MOVE:
		own_say(WIN_WENT, window, NULL, NULL);
		return 0;
	case WM_SIZING: {
		RECT *whole = (RECT *)lparam, frame = { 0 };
		if (window->shape <= 0)
			break;
		with_frame(window, &frame);
		int around_w = frame.right - frame.left, around_h = frame.bottom - frame.top, w = whole->right - whole->left - around_w, h = whole->bottom - whole->top - around_h;
		bool is_side = wparam == WMSZ_LEFT || wparam == WMSZ_RIGHT, is_top = wparam == WMSZ_TOP || wparam == WMSZ_TOPLEFT || wparam == WMSZ_TOPRIGHT;
		if (is_side || (wparam != WMSZ_TOP && wparam != WMSZ_BOTTOM && w < h * window->shape))
			h = max(1, (int)(w / window->shape + 0.5));
		else
			w = max(1, (int)(h * window->shape + 0.5));
		if (wparam == WMSZ_LEFT || wparam == WMSZ_TOPLEFT || wparam == WMSZ_BOTTOMLEFT)
			whole->left = whole->right - w - around_w;
		else
			whole->right = whole->left + w + around_w;
		if (is_top)
			whole->top = whole->bottom - h - around_h;
		else
			whole->bottom = whole->top + h + around_h;
		return TRUE;
	}
	case WM_GETMINMAXINFO: {
		RECT rect = { 0, 0, window->least_w, window->least_h };
		if (!window->least_w && !window->least_h)
			break;
		with_frame(window, &rect);
		((MINMAXINFO *)lparam)->ptMinTrackSize = (POINT){ rect.right - rect.left, rect.bottom - rect.top };
		return 0;
	}
	case WM_NCCALCSIZE:
		if (window->looks & WIN_FRAMED)
			break;
		// All of it is ours. What fills the screen would lie over its edges as far as borders are thick.
		if (wparam && IsZoomed(hwnd)) {
			MONITORINFO about = { .cbSize = sizeof about };
			GetMonitorInfoW(MonitorFromWindow(hwnd, MONITOR_DEFAULTTONEAREST), &about);
			((NCCALCSIZE_PARAMS *)lparam)->rgrc[0] = about.rcWork;
		}
		return 0;
	case WM_NCHITTEST: {
		if (window->looks & WIN_FRAMED)
			break;
		POINT at = { GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam) };
		ScreenToClient(hwnd, &at);
		RECT m = window->margin;
		// Only leads to what is below if that's a window of ours; that of another program isn't pressed then.
		bool is_beside = at.x < m.left || at.y < m.top || at.x >= window->w - m.right || at.y >= window->h - m.bottom;
		// Something pinned can show more than it takes, such as a popup that lies below it.
		if (!is_beside && (window->looks & WIN_PINNED) && (window->looks & WIN_CLEAR)) {
			EnterCriticalSection(&window->lock);
			is_beside = window->is_taken_partly;
			for (size_t i = 0; is_beside && i + 4 <= window->taken_count; i += 4) {
				const double *one = window->taken + i;
				is_beside = at.x < one[0] || at.y < one[1] || at.x >= one[0] + one[2] || at.y >= one[1] + one[3];
			}
			LeaveCriticalSection(&window->lock);
		}
		return (window->looks & WIN_THROUGH) || is_beside ? HTTRANSPARENT : HTCLIENT;
	}
	case WM_NCACTIVATE:
		// Else borders are drawn over it.
		if (!(window->looks & WIN_FRAMED))
			return DefWindowProcW(hwnd, message, wparam, -1);
		break;
	case WM_WINDOWPOSCHANGING:
		if ((window->looks & WIN_BOTTOM) && !(((WINDOWPOS *)lparam)->flags & SWP_NOZORDER))
			((WINDOWPOS *)lparam)->hwndInsertAfter = HWND_BOTTOM;
		break;
	case WM_DPICHANGED: {
		if (window->looks & (WIN_POPUP | WIN_THROUGH))
			return 0;
		double numbers[6] = { HIWORD(wparam) / 96.0 };
		RECT *to = (RECT *)lparam;
		own_say(WIN_SCALED, window, numbers, NULL);
		if (!(window->looks & WIN_PINNED))
			SetWindowPos(hwnd, NULL, to->left, to->top, to->right - to->left, to->bottom - to->top, SWP_NOZORDER | SWP_NOACTIVATE);
		return 0;
	}
	case WM_DISPLAYCHANGE:
		own_say(WIN_PLACES, NULL, NULL, NULL);
		break;
	case WM_SETTINGCHANGE:
		if (wparam == SPI_SETWORKAREA)
			own_say(WIN_PLACES, NULL, NULL, NULL);
		break;
	case OWN_BAR:
		if (wparam == ABN_POSCHANGED)
			own_say(WIN_PLACES, NULL, NULL, NULL);
		return 0;
	case WM_SETFOCUS:
	case WM_KILLFOCUS: {
		double numbers[6] = { message == WM_SETFOCUS };
		own_say(WIN_FOCUSED, window, numbers, NULL);
		return 0;
	}
	case WM_ACTIVATEAPP:
		if (!wparam)
			own_say(WIN_PRESSED_ELSEWHERE, window, NULL, NULL);
		break;
	case WM_NCLBUTTONDOWN:
	case WM_NCRBUTTONDOWN:
		own_say(WIN_PRESSED_ELSEWHERE, window, NULL, NULL);
		break;
	case WM_MOUSEACTIVATE:
		if (window->looks & (WIN_POPUP | WIN_NO_KEYBOARD))
			return MA_NOACTIVATE;
		break;
	case WM_SETCURSOR:
		if (LOWORD(lparam) != HTCLIENT)
			break;
		SetCursor(window->pointer);
		return TRUE;
	case WM_MOUSEMOVE:
		if (!window->is_tracked) {
			TRACKMOUSEEVENT track = { sizeof track, TME_LEAVE, hwnd, 0 };
			window->is_tracked = TrackMouseEvent(&track);
		}
		say_pointer(window, WIN_MOVED, GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam), 0, 0);
		return 0;
	case WM_MOUSELEAVE:
		window->is_tracked = false;
		own_say(WIN_LEFT, window, NULL, NULL);
		return 0;
	case WM_LBUTTONDOWN:
	case WM_LBUTTONUP:
		say_button(window, lparam, 1, message == WM_LBUTTONDOWN);
		return 0;
	case WM_MBUTTONDOWN:
	case WM_MBUTTONUP:
		say_button(window, lparam, 2, message == WM_MBUTTONDOWN);
		return 0;
	case WM_RBUTTONDOWN:
	case WM_RBUTTONUP:
		say_button(window, lparam, 3, message == WM_RBUTTONDOWN);
		return 0;
	case WM_CAPTURECHANGED:
		window->buttons = 0;
		return 0;
	case WM_MOUSEWHEEL:
	case WM_MOUSEHWHEEL: {
		POINT at = { GET_X_LPARAM(lparam), GET_Y_LPARAM(lparam) };
		ScreenToClient(hwnd, &at);
		double steps = GET_WHEEL_DELTA_WPARAM(wparam) / 120.0;
		bool is_down = message == WM_MOUSEWHEEL;
		say_pointer(window, WIN_WHEEL, at.x, at.y, is_down ? 0 : steps, is_down ? -steps : 0);
		return 0;
	}
	case WM_POINTERDOWN:
	case WM_POINTERUPDATE:
	case WM_POINTERUP:
	case WM_POINTERCAPTURECHANGED:
		if (say_finger(window, message, wparam, lparam))
			return 0;
		break;
	case WM_SYSKEYDOWN:
		// Closing and the menu of the window are Windows', as they're the desktop's elsewhere.
		if (wparam == VK_F4 || wparam == VK_SPACE)
			break;
		say_key(window, message, wparam, lparam);
		return 0;
	case WM_KEYDOWN:
		say_key(window, message, wparam, lparam);
		return 0;
	case WM_KEYUP:
	case WM_SYSKEYUP: // or else Alt alone leads to a menu, that there isn't
		return 0;
	case WM_CHAR:
		say_character(window, (wchar_t)wparam);
		return 0;
	case WM_IME_SETCONTEXT:
		return DefWindowProcW(hwnd, message, wparam, lparam & ~(LPARAM)ISC_SHOWUICOMPOSITIONWINDOW);
	case WM_IME_STARTCOMPOSITION:
		return 0;
	case WM_IME_COMPOSITION:
		say_composed(window, lparam);
		return 0;
	case WM_IME_ENDCOMPOSITION: {
		double numbers[6] = { -1, -1, -1, 0, 0 };
		own_say(WIN_IME, window, numbers, NULL);
		return 0;
	}
	}
	return DefWindowProcW(hwnd, message, wparam, lparam);
}

// The thread --------------------------------------------------------------------------------------

static LRESULT CALLBACK desk_procedure(HWND hwnd, UINT message, WPARAM wparam, LPARAM lparam)
{
	if (message == OWN_CALL)
		return ((int (*)(void *))wparam)((void *)lparam);
	if (message == OWN_SHOWN) {
		say_frames();
		return 0;
	}
	if (own_desk_passing(message, wparam, lparam))
		return 0;
	return DefWindowProcW(hwnd, message, wparam, lparam);
}

static DWORD WINAPI run(void *is_there)
{
	OleInitialize(NULL);
	WNDCLASSEXW about = { .cbSize = sizeof about, .style = CS_HREDRAW | CS_VREDRAW, .lpfnWndProc = window_procedure, .hInstance = GetModuleHandleW(NULL), .lpszClassName = L"own window" };
	// Of pdog.exe; luajit.exe has none.
	about.hIcon = LoadIconW(about.hInstance, MAKEINTRESOURCEW(1));
	about.hIconSm = LoadImageW(about.hInstance, MAKEINTRESOURCEW(1), IMAGE_ICON, GetSystemMetrics(SM_CXSMICON), GetSystemMetrics(SM_CYSMICON), 0);
	RegisterClassExW(&about);
	about.lpfnWndProc = desk_procedure, about.lpszClassName = L"own desk";
	RegisterClassExW(&about);
	LPCWSTR shapes[WIN_POINTER_SHAPES] = { NULL, IDC_ARROW, IDC_HAND, IDC_IBEAM, IDC_WAIT, IDC_APPSTARTING, IDC_HELP, IDC_CROSS, IDC_SIZEALL, IDC_NO, IDC_SIZENS, IDC_SIZEWE, IDC_SIZENWSE, IDC_SIZENESW };
	for (int shape = 1; shape < WIN_POINTER_SHAPES; shape++)
		pointers[shape] = LoadCursorW(NULL, shapes[shape]);
	own_desk = CreateWindowExW(0, L"own desk", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, NULL, about.hInstance, NULL);
	SetEvent(is_there);
	if (!own_desk)
		return 1;
	MSG message;
	while (GetMessageW(&message, NULL, 0, 0) > 0) {
		TranslateMessage(&message);
		DispatchMessageW(&message);
	}
	return 0;
}

bool own_start_windows(void)
{
	if (own_desk)
		return true;
	HANDLE is_there = own_get_port() ? CreateEventW(NULL, TRUE, FALSE, NULL) : NULL;
	wants_frames = CreateSemaphoreW(NULL, 0, 1, NULL);
	InitializeCriticalSection(&events_lock);
	HANDLE thread = is_there && wants_frames ? CreateThread(NULL, 0, run, is_there, 0, NULL) : NULL;
	if (thread)
		WaitForSingleObject(is_there, INFINITE);
	HANDLE paces = own_desk ? CreateThread(NULL, 0, pace, NULL, 0, NULL) : NULL;
	if (paces)
		CloseHandle(paces);
	if (thread)
		CloseHandle(thread);
	if (is_there)
		CloseHandle(is_there);
	if (!own_desk)
		SetLastError(ERROR_NOT_SUPPORTED);
	return own_desk != NULL;
}

int own_there(int (*what)(void *), void *with)
{
	return own_start_windows() ? (int)SendMessageW(own_desk, OWN_CALL, (WPARAM)what, (LPARAM)with) : own_failure();
}

bool own_there_later(UINT message, WPARAM with, LPARAM with_too)
{
	return own_start_windows() && PostMessageW(own_desk, message, with, with_too);
}

bool own_wait_there(HANDLE done, DWORD most_ms)
{
	double end = win_now_ms() + most_ms;
	for (;;) {
		double left = end - win_now_ms();
		DWORD what = MsgWaitForMultipleObjects(1, &done, FALSE, left > 0 ? (DWORD)left : 0, QS_SENDMESSAGE | QS_POSTMESSAGE | QS_PAINT);
		if (what == WAIT_OBJECT_0)
			return true;
		if (what != WAIT_OBJECT_0 + 1)
			return false;
		// What Lua asks for, and pictures; no input.
		MSG message;
		while (PeekMessageW(&message, NULL, OWN_CALL, OWN_DRAG, PM_REMOVE | PM_NOYIELD) || PeekMessageW(&message, NULL, WM_PAINT, WM_PAINT, PM_REMOVE))
			DispatchMessageW(&message);
	}
}

// What Lua asks for -------------------------------------------------------------------------------

typedef struct {
	win_window *window, *above;
	wchar_t *title;
	int x, y, w, h, z;
	double *numbers;
} asked;

static int open_there(void *with)
{
	asked *a = with;
	win_window *window = a->window;
	int looks = window->looks;
	bool is_ordinary = !(looks & (WIN_POPUP | WIN_PINNED | WIN_THROUGH));
	DWORD style = is_ordinary ? WS_OVERLAPPEDWINDOW : WS_POPUP, more = 0;
	if (looks & WIN_CLEAR)
		more |= WS_EX_LAYERED;
	if (!is_ordinary)
		more |= WS_EX_TOOLWINDOW;
	if (looks & (WIN_TOPMOST | WIN_POPUP | WIN_THROUGH))
		more |= WS_EX_TOPMOST;
	if (looks & (WIN_POPUP | WIN_THROUGH | WIN_NO_KEYBOARD))
		more |= WS_EX_NOACTIVATE;
	if (looks & WIN_THROUGH)
		more |= WS_EX_TRANSPARENT;
	window->number = ++last_number;
	int anywhere = is_ordinary ? CW_USEDEFAULT : 0;
	if (!CreateWindowExW(more, L"own window", a->title, style, anywhere, anywhere, anywhere, anywhere, a->above ? a->above->hwnd : NULL, NULL, GetModuleHandleW(NULL), window))
		return own_failure();
	window->next = windows;
	windows = window;
	window->pointer = pointers[WIN_POINTER_ARROW];
	// Until a text field wants them.
	window->typing = ImmAssociateContext(window->hwnd, NULL);
	RECT inner;
	GetClientRect(window->hwnd, &inner);
	window->w = inner.right, window->h = inner.bottom;
	window->target.lpVtbl = &own_target;
	if (!(looks & WIN_THROUGH))
		RegisterDragDrop(window->hwnd, &window->target);
	return 0;
}

GIVEN win_window *win_window_open(int looks, win_window *above, const char *title)
{
	win_window *window = calloc(1, sizeof *window);
	asked a = { .window = window, .above = above, .title = own_wide(title, -1) };
	if (!window || !a.title) {
		free(window);
		free(a.title);
		return own_nothing(ERROR_NOT_ENOUGH_MEMORY);
	}
	window->looks = looks;
	InitializeCriticalSection(&window->lock);
	int result = own_there(open_there, &a);
	free(a.title);
	if (result >= 0)
		return window;
	DeleteCriticalSection(&window->lock);
	free(window);
	return own_nothing((DWORD)-result);
}

static void leave_bar(win_window *window)
{
	APPBARDATA bar = { .cbSize = sizeof bar, .hWnd = window->hwnd };
	if (window->is_bar)
		SHAppBarMessage(ABM_REMOVE, &bar);
	window->is_bar = false;
}

static int close_there(void *with)
{
	win_window *window = with;
	own_forget(window);
	for (win_window **at = &windows; *at; at = &(*at)->next)
		if (*at == window) {
			*at = window->next;
			break;
		}
	if (window->hwnd) {
		leave_bar(window);
		if (window->typing)
			ImmAssociateContext(window->hwnd, window->typing);
		RevokeDragDrop(window->hwnd);
		DestroyWindow(window->hwnd);
	}
	return 0;
}

GIVEN void win_window_close(win_window *window)
{
	own_there(close_there, window);
	if (window->picture) {
		SelectObject(window->picture, window->before);
		DeleteDC(window->picture);
		DeleteObject(window->bitmap);
	}
	DeleteCriticalSection(&window->lock);
	free(window->taken);
	free(window);
}

GIVEN int win_window_number(win_window *window)
{
	return window->number;
}

static int name_there(void *with)
{
	asked *a = with;
	return SetWindowTextW(a->window->hwnd, a->title) ? 0 : own_failure();
}

GIVEN int win_window_name(win_window *window, const char *title)
{
	asked a = { .window = window, .title = own_wide(title, -1) };
	int result = a.title ? own_there(name_there, &a) : own_failure();
	free(a.title);
	return result;
}

static int put_there(void *with)
{
	asked *a = with;
	RECT rect = { a->x, a->y, a->x + a->w, a->y + a->h };
	with_frame(a->window, &rect);
	UINT order = a->window->looks & WIN_BOTTOM ? 0 : SWP_NOZORDER;
	return SetWindowPos(a->window->hwnd, HWND_BOTTOM, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top, SWP_NOACTIVATE | order) ? 0 : own_failure();
}

GIVEN int win_window_put(win_window *window, int x, int y, int w, int h)
{
	asked a = { .window = window, .x = x, .y = y, .w = w, .h = h };
	return own_there(put_there, &a);
}

static int least_there(void *with)
{
	asked *a = with;
	a->window->least_w = a->w, a->window->least_h = a->h;
	return 0;
}

GIVEN int win_window_least(win_window *window, int w, int h)
{
	asked a = { .window = window, .w = w, .h = h };
	return own_there(least_there, &a);
}

static int shape_there(void *with)
{
	asked *a = with;
	a->window->shape = *a->numbers;
	return 0;
}

GIVEN int win_window_shape(win_window *window, double shape)
{
	asked a = { .window = window, .numbers = &shape };
	return own_there(shape_there, &a);
}

static int margin_there(void *with)
{
	asked *a = with;
	a->window->margin = (RECT){ a->x, a->y, a->w, a->h };
	return 0;
}

GIVEN int win_window_margin(win_window *window, int left, int top, int right, int bottom)
{
	asked a = { .window = window, .x = left, .y = top, .w = right, .h = bottom };
	return own_there(margin_there, &a);
}

static int about_there(void *with)
{
	asked *a = with;
	HWND hwnd = a->window->hwnd;
	RECT inner, outer;
	POINT at = { 0, 0 };
	if (!GetClientRect(hwnd, &inner) || !GetWindowRect(hwnd, &outer) || !ClientToScreen(hwnd, &at))
		return own_failure();
	double all[WIN_WINDOW_ABOUT] = { at.x, at.y, inner.right, inner.bottom, outer.left, outer.top, outer.right - outer.left, outer.bottom - outer.top, scale_of(hwnd), state_of(hwnd) };
	memcpy(a->numbers, all, sizeof all);
	return 0;
}

GIVEN int win_window_about(win_window *window, double *about)
{
	asked a = { .window = window, .numbers = about };
	return own_there(about_there, &a);
}

typedef struct { double *numbers; size_t count, found; } standing;

static BOOL CALLBACK stand(HWND hwnd, LPARAM given)
{
	standing *all = (standing *)given;
	DWORD process = 0, is_cloaked = 0;
	wchar_t kind[16] = L"";
	RECT rect;
	if (!IsWindowVisible(hwnd) || IsIconic(hwnd))
		return TRUE;
	GetWindowThreadProcessId(hwnd, &process);
	GetClassNameW(hwnd, kind, 16);
	win_window *own = process == GetCurrentProcessId() && !wcscmp(kind, L"own window") ? (win_window *)GetWindowLongPtrW(hwnd, GWLP_USERDATA) : NULL;
	// Cloaked: on another virtual desktop, or an app that sleeps.
	if (SUCCEEDED(DwmGetWindowAttribute(hwnd, DWMWA_CLOAKED, &is_cloaked, sizeof is_cloaked)) && is_cloaked)
		return TRUE;
	if (own ? own->looks & (WIN_POPUP | WIN_THROUGH) : !wcscmp(kind, L"Progman") || !wcscmp(kind, L"WorkerW") || (GetWindowLongPtrW(hwnd, GWL_EXSTYLE) & WS_EX_TRANSPARENT))
		return TRUE;
	if (own) {
		GetClientRect(hwnd, &rect);
		MapWindowPoints(hwnd, NULL, (POINT *)&rect, 2);
	// Without the edges that nobody sees, by which it can be pulled.
	} else if (FAILED(DwmGetWindowAttribute(hwnd, DWMWA_EXTENDED_FRAME_BOUNDS, &rect, sizeof rect)) && !GetWindowRect(hwnd, &rect))
		return TRUE;
	if (IsRectEmpty(&rect))
		return TRUE;
	if ((all->found + 1) * WIN_STAND <= all->count) {
		double one[WIN_STAND] = { own ? own->number : 0, rect.left, rect.top, rect.right - rect.left, rect.bottom - rect.top };
		memcpy(all->numbers + all->found * WIN_STAND, one, sizeof one);
	}
	all->found++;
	return TRUE;
}

static int stands_there(void *with)
{
	return EnumWindows(stand, (LPARAM)with) ? (int)((standing *)with)->found : own_failure();
}

GIVEN int win_stands(double *numbers, size_t count)
{
	standing all = { numbers, count, 0 };
	return own_there(stands_there, &all);
}

static int take_keyboard_there(void *with)
{
	win_window *window = with;
	if (IsIconic(window->hwnd))
		ShowWindow(window->hwnd, SW_RESTORE);
	SetForegroundWindow(window->hwnd);
	SetFocus(window->hwnd);
	return 0;
}

GIVEN int win_window_take_keyboard(win_window *window)
{
	return own_there(take_keyboard_there, window);
}

static int hide_there(void *with)
{
	asked *a = with;
	BOOL is_hidden = a->z != 0;
	HRESULT result = DwmSetWindowAttribute(a->window->hwnd, DWMWA_CLOAK, &is_hidden, sizeof is_hidden);
	if (is_hidden && FAILED(result))
		return -(int)ERROR_NOT_SUPPORTED;
	a->window->is_hidden = is_hidden;
	return 0;
}

static int set_hidden_by_program_there(void *with)
{
	asked *a = with;
	win_window *window = a->window;
	window->is_hidden_by_program = a->z != 0;
	if (window->is_shown) {
		// SW_SHOWNA leaves a window maximized or minimized, and gives it no keyboard.
		ShowWindow(window->hwnd, window->is_hidden_by_program ? SW_HIDE : SW_SHOWNA);
		if (!window->is_hidden_by_program && window->wants_frame && !IsIconic(window->hwnd))
			ReleaseSemaphore(wants_frames, 1, NULL);
	} else if (!window->is_hidden_by_program && window->wants_frame) {
		// Its first picture came while it was hidden, so it's shown now.
		SendMessageW(window->hwnd, OWN_SHOWN, 0, 0);
	}
	return 0;
}

GIVEN int win_window_set_hidden_by_program(win_window *window, int is_hidden)
{
	asked a = { .window = window, .z = is_hidden };
	return own_there(set_hidden_by_program_there, &a);
}

GIVEN int win_window_hide(win_window *window, int is_hidden)
{
	asked a = { .window = window, .z = is_hidden };
	int result = own_there(hide_there, &a);
	if (result >= 0 && !is_hidden && window->is_shown && win_window_is_on_desktop(window))
		own_there(take_keyboard_there, window);
	return result;
}

static int grab_there(void *with)
{
	asked *a = with;
	ReleaseCapture();
	// SC_MOVE with 2, for "by the pointer"; the edges have the same numbers here as there.
	return PostMessageW(a->window->hwnd, WM_SYSCOMMAND, a->z ? SC_SIZE + a->z : SC_MOVE + HTCAPTION, 0) ? 0 : own_failure();
}

GIVEN int win_window_grab(win_window *window, int edge)
{
	asked a = { .window = window, .z = edge >= 0 && edge <= 8 ? edge : 0 };
	return own_there(grab_there, &a);
}

static int fill_there(void *with)
{
	asked *a = with;
	ShowWindow(a->window->hwnd, a->z ? SW_MAXIMIZE : SW_RESTORE);
	return 0;
}

GIVEN int win_window_fill(win_window *window, int is_full)
{
	asked a = { .window = window, .z = is_full };
	return own_there(fill_there, &a);
}

GIVEN int win_window_menu(win_window *window, int x, int y)
{
	return PostMessageW(window->hwnd, OWN_MENU, 0, MAKELPARAM(x, y)) ? 0 : own_failure();
}

static int pointer_there(void *with)
{
	asked *a = with;
	a->window->pointer = pointers[a->z];
	if (a->window->is_tracked)
		SetCursor(a->window->pointer);
	return 0;
}

GIVEN int win_window_pointer(win_window *window, int shape)
{
	asked a = { .window = window, .z = shape >= 0 && shape < WIN_POINTER_SHAPES ? shape : WIN_POINTER_ARROW };
	return own_there(pointer_there, &a);
}

static int typing_there(void *with)
{
	asked *a = with;
	win_window *window = a->window;
	if (!a->z != !window->is_typing) {
		if (a->z)
			ImmAssociateContext(window->hwnd, window->typing);
		else {
			HIMC context = ImmGetContext(window->hwnd);
			if (context) {
				ImmNotifyIME(context, NI_COMPOSITIONSTR, CPS_CANCEL, 0);
				ImmReleaseContext(window->hwnd, context);
			}
			window->typing = ImmAssociateContext(window->hwnd, NULL);
		}
		window->is_typing = a->z;
	}
	HIMC context = a->z ? ImmGetContext(window->hwnd) : NULL;
	if (context) {
		RECT caret = { a->x, a->y, a->x + a->w, a->y + a->h };
		CANDIDATEFORM list = { 0, CFS_EXCLUDE, { a->x, a->y + a->h }, caret };
		COMPOSITIONFORM text = { CFS_POINT, { a->x, a->y }, caret };
		ImmSetCandidateWindow(context, &list);
		ImmSetCompositionWindow(context, &text);
		ImmReleaseContext(window->hwnd, context);
	}
	return 0;
}

GIVEN int win_window_typing(win_window *window, int is_on, int x, int y, int w, int h)
{
	asked a = { .window = window, .x = x, .y = y, .w = w, .h = h, .z = is_on };
	return own_there(typing_there, &a);
}

static int keep_there(void *with)
{
	asked *a = with;
	win_window *window = a->window;
	static const UINT edges[] = { 0, ABE_LEFT, ABE_TOP, ABE_RIGHT, ABE_BOTTOM };
	if (a->z < 1 || a->z > 4) {
		leave_bar(window);
		return 0;
	}
	MONITORINFO screen = { .cbSize = sizeof screen };
	GetMonitorInfoW(MonitorFromWindow(window->hwnd, MONITOR_DEFAULTTONEAREST), &screen);
	APPBARDATA bar = { .cbSize = sizeof bar, .hWnd = window->hwnd, .uCallbackMessage = OWN_BAR, .uEdge = edges[a->z], .rc = screen.rcMonitor };
	if (!window->is_bar && !SHAppBarMessage(ABM_NEW, &bar))
		return -ERROR_NOT_SUPPORTED;
	window->is_bar = true;
	// Twice, as the first answer moves it past other bars, and then it's as thick as what is left.
	for (int pass = 0; pass < 2; pass++) {
		switch (bar.uEdge) {
		case ABE_LEFT: bar.rc.right = bar.rc.left + a->w; break;
		case ABE_TOP: bar.rc.bottom = bar.rc.top + a->w; break;
		case ABE_RIGHT: bar.rc.left = bar.rc.right - a->w; break;
		default: bar.rc.top = bar.rc.bottom - a->w;
		}
		SHAppBarMessage(pass ? ABM_SETPOS : ABM_QUERYPOS, &bar);
	}
	a->numbers[0] = bar.rc.left, a->numbers[1] = bar.rc.top, a->numbers[2] = bar.rc.right - bar.rc.left, a->numbers[3] = bar.rc.bottom - bar.rc.top;
	return 0;
}

GIVEN int win_window_keep_free(win_window *window, int edge, int thickness, double *place)
{
	asked a = { .window = window, .z = edge, .w = thickness, .numbers = place };
	memset(place, 0, WIN_PLACE * sizeof *place);
	return own_there(keep_there, &a);
}

GIVEN int win_modifiers(void)
{
	return (GetAsyncKeyState(VK_SHIFT) < 0) | (GetAsyncKeyState(VK_CONTROL) < 0) << 1 | (GetAsyncKeyState(VK_MENU) < 0) << 2 | (GetAsyncKeyState(VK_LWIN) < 0 || GetAsyncKeyState(VK_RWIN) < 0) << 3;
}

typedef struct {
	int left;
	MONITORINFOEXW about;
	double scale;
} screen_wanted;

static BOOL CALLBACK each_screen(HMONITOR monitor, HDC dc, RECT *rect, LPARAM with)
{
	(void)dc, (void)rect;
	screen_wanted *wanted = (screen_wanted *)with;
	if (wanted->left--)
		return TRUE;
	wanted->about.cbSize = sizeof wanted->about;
	GetMonitorInfoW(monitor, (MONITORINFO *)&wanted->about);
	// GetDpiForMonitor is in a library of its own, shcore.dll, which Windows has since 8.1.
	HMODULE library = LoadLibraryExW(L"shcore.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
	HRESULT(WINAPI * density)(HMONITOR, int, UINT *, UINT *) = library ? (HRESULT(WINAPI *)(HMONITOR, int, UINT *, UINT *))(void (*)(void))GetProcAddress(library, "GetDpiForMonitor") : NULL;
	UINT x = 96, y = 96;
	if (density)
		density(monitor, 0, &x, &y);
	if (library)
		FreeLibrary(library);
	wanted->scale = x / 96.0;
	return FALSE;
}

GIVEN int win_screen(int index, double *about, unsigned char *room, size_t size)
{
	screen_wanted wanted = { .left = index };
	memset(about, 0, WIN_SCREEN * sizeof *about);
	if (index < 0 || EnumDisplayMonitors(NULL, NULL, each_screen, (LPARAM)&wanted) || !wanted.about.cbSize)
		return 0;
	RECT all = wanted.about.rcMonitor, work = wanted.about.rcWork;
	double numbers[WIN_SCREEN] = { all.left, all.top, all.right - all.left, all.bottom - all.top, work.left, work.top, work.right - work.left, work.bottom - work.top, wanted.scale,
		(wanted.about.dwFlags & MONITORINFOF_PRIMARY) != 0 };
	memcpy(about, numbers, sizeof numbers);
	DISPLAY_DEVICEW monitor = { .cb = sizeof monitor };
	wchar_t both[200];
	bool is_known = EnumDisplayDevicesW(wanted.about.szDevice, 0, &monitor, EDD_GET_DEVICE_INTERFACE_NAME);
	swprintf(both, 200, L"%ls\n%ls", wanted.about.szDevice, is_known ? monitor.DeviceID : L"");
	return own_give(own_text(both, -1), room, size);
}
