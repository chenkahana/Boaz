#ifndef BOAZ_CHROMIUM_HOST_H_
#define BOAZ_CHROMIUM_HOST_H_

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define BOAZ_HOST_ABI_VERSION 62u

typedef enum BoazHostDevToolsAction {
  BOAZ_DEVTOOLS_SHOW, BOAZ_DEVTOOLS_CONSOLE, BOAZ_DEVTOOLS_INSPECT,
  BOAZ_DEVTOOLS_STORAGE, BOAZ_DEVTOOLS_PERFORMANCE, BOAZ_DEVTOOLS_LIGHTHOUSE
} BoazHostDevToolsAction;
/* POPUP: a popup-type window (window.open features, chrome.windows.create type "popup"): the page alone. */
typedef enum BoazHostWindowRole {
  BOAZ_WINDOW_BROWSING, BOAZ_WINDOW_DEVTOOLS, BOAZ_WINDOW_POPUP
} BoazHostWindowRole;
/* Context-menu commands Boaz runs itself instead of Chromium (menu_command). */
typedef enum BoazHostMenuCommand {
  BOAZ_MENU_OPEN_INCOGNITO, BOAZ_MENU_OPEN_SPLIT, BOAZ_MENU_QR_CODE,
  /* Share… for the page or link at url, or for the image at url. */
  BOAZ_MENU_SHARE, BOAZ_MENU_SHARE_IMAGE,
  BOAZ_MENU_SEND_TO_DEVICES,
  /* Summarize Page, beside ask_about_page's Explain and Ask About This Page. */
  BOAZ_MENU_SUMMARIZE_PAGE
} BoazHostMenuCommand;
/* BoazHostWindowOptions.menu_features: the window's pages offer these menu commands. */
typedef enum BoazHostMenuFeature {
  BOAZ_MENU_FEATURE_SPLIT = 1u << 0, BOAZ_MENU_FEATURE_INCOGNITO = 1u << 1,
  BOAZ_MENU_FEATURE_SEND_TO_DEVICES = 1u << 2
} BoazHostMenuFeature;
/* Rebindable shortcuts the context menu shows next to Chromium's own items. */
typedef enum BoazHostMenuShortcutCommand {
  BOAZ_MENU_SHORTCUT_BACK, BOAZ_MENU_SHORTCUT_FORWARD, BOAZ_MENU_SHORTCUT_RELOAD,
  BOAZ_MENU_SHORTCUT_VIEW_SOURCE, BOAZ_MENU_SHORTCUT_PICTURE_IN_PICTURE
} BoazHostMenuShortcutCommand;
/* key is an NSMenuItem key equivalent (a character or NS*FunctionKey); modifiers are NSEvent modifier flags. */
typedef struct BoazHostMenuShortcut {
  BoazHostMenuShortcutCommand command;
  uint16_t key;
  uint64_t modifiers;
} BoazHostMenuShortcut;
typedef uint64_t BoazHostWindow;
typedef uint64_t BoazHostPage;
typedef uint64_t BoazHostDocument;
typedef uint64_t BoazHostProfile;
typedef struct BoazHostViewport {
  int32_t width, height;
  double dpr;
  uint8_t mobile, touch, landscape;
  int32_t max_touch_points;
} BoazHostViewport;
/* Media: 0 screen, 1 print. Preferences: 0 system, 1 first, 2 second.
 * First/second: light/dark, no-preference/reduce, no-preference/more.
 * Vision: none, blurredVision, reducedContrast, achromatopsia,
 * deuteranopia, protanopia, tritanopia (0...6). */
typedef struct BoazHostMedia {
  int32_t type, color_scheme, reduced_motion, contrast, vision;
  uint8_t forced_colors;
} BoazHostMedia;
typedef struct BoazHostNetwork {
  double latency_ms, download_bytes_per_second, upload_bytes_per_second;
  uint8_t offline;
} BoazHostNetwork;
typedef struct BoazHostSensors {
  double latitude, longitude, accuracy;
  uint8_t has_location;
  const char* timezone;
  size_t timezone_length;
  const char* locale;
  size_t locale_length;
} BoazHostSensors;
typedef enum BoazHostEmulationStatus {
  BOAZ_EMULATION_SUCCESS, BOAZ_EMULATION_INVALID, BOAZ_EMULATION_UNAVAILABLE,
  BOAZ_EMULATION_PROTOCOL_ERROR, BOAZ_EMULATION_TIMEOUT,
  BOAZ_EMULATION_NAVIGATION, BOAZ_EMULATION_CLOSED
} BoazHostEmulationStatus;
typedef void (*BoazHostEmulationCompletion)(void* context, BoazHostPage page,
    uint64_t request, BoazHostEmulationStatus status);
/* Synchronous borrowed native defaults. Metadata JSON has Chromium's typed UA metadata fields. */
typedef void (*BoazHostUserAgentVisitor)(void* context, const char* user_agent,
    const char* navigator_platform, const char* metadata_json);
typedef enum BoazHostCaptureStatus {
  BOAZ_CAPTURE_SUCCESS, BOAZ_CAPTURE_INVALID_TARGET, BOAZ_CAPTURE_NAVIGATION,
  BOAZ_CAPTURE_CLOSED, BOAZ_CAPTURE_RENDERER_FAILED, BOAZ_CAPTURE_TIMEOUT,
  BOAZ_CAPTURE_BUSY, BOAZ_CAPTURE_TOO_LARGE, BOAZ_CAPTURE_FAILED, BOAZ_CAPTURE_CANCELLED
} BoazHostCaptureStatus;
/* Accepted requests complete once, posted on the UI thread. PNG bytes are borrowed
 * during this callback only, at most 8 MiB. Failure supplies no bytes. */
typedef void (*BoazHostCaptureCompletion)(void* context, BoazHostPage page,
    uint64_t request, BoazHostCaptureStatus status, const uint8_t* png, size_t size);
/* save_mhtml: the file's size on success, 0 otherwise. */
typedef void (*BoazHostFileCompletion)(void* context, BoazHostPage page,
    uint64_t request, BoazHostCaptureStatus status, int64_t size);
/* read_scroll_position: CSS pixels; 0, 0 on failure. */
typedef void (*BoazHostScrollCompletion)(void* context, BoazHostPage page,
    uint64_t request, BoazHostCaptureStatus status, double x, double y);
typedef enum BoazHostScriptStatus {
  BOAZ_SCRIPT_SUCCESS, BOAZ_SCRIPT_INVALID_TARGET, BOAZ_SCRIPT_NAVIGATION,
  BOAZ_SCRIPT_CLOSED, BOAZ_SCRIPT_RENDERER_FAILED, BOAZ_SCRIPT_TIMEOUT,
  BOAZ_SCRIPT_INVALID_ARGUMENT, BOAZ_SCRIPT_BUSY
} BoazHostScriptStatus;
/* Posted once for accepted operations. JSON is borrowed during callback only;
 * failures have no result. Callbacks cannot reenter the host API. */
typedef void (*BoazHostScriptCompletion)(void* context, BoazHostPage page,
    BoazHostDocument document, BoazHostScriptStatus status, const char* result_json);

typedef enum BoazHostResult {
  BOAZ_HOST_OK = 0,
  BOAZ_HOST_INVALID_ARGUMENT = 1,
  BOAZ_HOST_INVALID_HANDLE = 2,
  BOAZ_HOST_CLOSING = 3,
  BOAZ_HOST_WRONG_THREAD = 4,
  BOAZ_HOST_UNAVAILABLE = 5
} BoazHostResult;

typedef void (*BoazHostBlockingCompletion)(void* context, BoazHostResult result);

typedef void (*BoazHostProfileCompletion)(void* context, BoazHostResult result,
                                          BoazHostProfile profile);

typedef enum BoazHostCacheStatus { BOAZ_CACHE_SUCCESS, BOAZ_CACHE_FAILED } BoazHostCacheStatus;
typedef void (*BoazHostCacheCompletion)(void* context, BoazHostProfile profile,
    uint64_t request, BoazHostCacheStatus status);

/* UTF-8 strings. expires_unix 0 is a session cookie. same_site: 0 unspecified,
 * 1 none, 2 lax, 3 strict. */
typedef struct BoazHostCookie {
  const char* name;
  const char* value;
  const char* domain;
  const char* path;
  double expires_unix;
  uint8_t secure, http_only;
  int32_t same_site;
} BoazHostCookie;
typedef void (*BoazHostCookieImportCompletion)(void* context, uint64_t request,
    BoazHostResult status, uint32_t imported, uint32_t rejected);

typedef enum BoazHostAutomationState { BOAZ_AUTOMATION_DISABLED, BOAZ_AUTOMATION_STARTING,
  BOAZ_AUTOMATION_READY, BOAZ_AUTOMATION_FAILED } BoazHostAutomationState;
typedef void (*BoazHostAutomationVisitor)(void* context, BoazHostAutomationState state,
    uint8_t requested_at_startup, uint16_t port, const char* error);

typedef enum BoazHostPageEvent {
  BOAZ_HOST_PAGE_CREATED = 0,
  BOAZ_HOST_PAGE_CHANGED = 1,
  BOAZ_HOST_PAGE_CLOSING = 2,
  BOAZ_HOST_PAGE_CLOSE_CANCELLED = 3,
  BOAZ_HOST_PAGE_CLOSED = 4,
  BOAZ_HOST_PAGE_RENDERER_FAILED = 5,
  BOAZ_HOST_PAGE_VIEW_WILL_CHANGE = 6,
  BOAZ_HOST_PAGE_VIEW_CHANGED = 7
} BoazHostPageEvent;

/* Callback strings are borrowed UTF-8 and expire when the callback returns. */
typedef struct BoazHostPageState {
  size_t size;
  BoazHostPage page;
  BoazHostWindow window;
  uint64_t document_generation;
  const char* url;
  const char* title;
  int32_t extension_tab_id;
  int32_t extension_window_id;
  uint8_t loading;
  uint8_t can_go_back;
  uint8_t can_go_forward;
  uint8_t active;
  uint8_t audible;
  uint8_t muted;
  int32_t find_match_count;
  int32_t find_active_match;
  uint8_t find_final;
  int32_t load_error;
  const char* failed_url;
  /* A main-frame navigation is under way and its page hasn't painted yet; the
   * old page's frame is still showing. pending_host names the site it waits on. */
  uint8_t awaiting_paint;
  const char* pending_host;
} BoazHostPageState;

typedef struct BoazHostWindowLayout {
  size_t size;
  BoazHostWindow window;
  BoazHostPage first;
  BoazHostPage second;
  BoazHostPage active;
  uint8_t vertical;
  uint8_t content_fullscreen;
  double first_ratio;
} BoazHostWindowLayout;

/* Native UI owns these objects through window_closed. Service callbacks are
 * synchronous, must not reenter the API, and may only update native UI.
 * The event is a borrowed NSEvent, valid only during handle_key. */
typedef struct BoazHostWindowOptions {
  size_t size;
  void* native_nswindow;
  void* context;
  void* (*content_view)(void* context);
  void* (*address_field)(void* context);
  void (*focus_address)(void* context);
  void (*focus_toolbar)(void* context);
  uint8_t (*handle_key)(void* context, void* native_nsevent);
  void (*exclusive_access_notice)(void* context, const char* text,
                                  uint8_t visible);
  /* BoazHostMenuFeature bits; commands without their bit stay out of the context menu. */
  uint32_t menu_features;
  /* Optional. Where an extension's popup or dialog points: the shown button for extension_id, or the extensions
   * button when extension_id is null or its button isn't shown. Writes a borrowed NSView in this window and its
   * local bounds (x, y, width, height); returns 0 without one. */
  uint8_t (*extension_anchor)(void* context, const char* extension_id, void** native_nsview, double* bounds);
  /* Optional. Shows an extension's side panel (a borrowed NSView, kept until replaced or removed; title is borrowed
   * UTF-8) at the window's trailing edge, or removes it when native_nsview is null. */
  void (*extension_side_panel)(void* context, void* native_nsview, const char* title);
} BoazHostWindowOptions;

typedef enum BoazHostDownloadState {
  BOAZ_DOWNLOAD_PROGRESS, BOAZ_DOWNLOAD_COMPLETE, BOAZ_DOWNLOAD_CANCELLED, BOAZ_DOWNLOAD_INTERRUPTED
} BoazHostDownloadState;
typedef enum BoazHostDownloadAction {
  BOAZ_DOWNLOAD_PAUSE, BOAZ_DOWNLOAD_RESUME, BOAZ_DOWNLOAD_CANCEL
} BoazHostDownloadAction;
typedef struct BoazHostDownload {
  uint64_t id;
  const char* filename;
  int64_t received, total;
  BoazHostDownloadState state;
  int32_t interrupt_reason, danger_type;
  uint8_t paused, can_resume, dangerous, removed;
} BoazHostDownload;
/* Borrowed snapshot; copy before returning. Never reenter the host. */
typedef void (*BoazHostDownloadVisitor)(void* context, BoazHostProfile profile,
    const BoazHostDownload* download);

/* DISABLED: this build does not register the Widevine component. NOT_INSTALLED: enabled, no compatible CDM yet. */
typedef enum BoazHostWidevineState {
  BOAZ_WIDEVINE_DISABLED, BOAZ_WIDEVINE_NOT_INSTALLED, BOAZ_WIDEVINE_READY
} BoazHostWidevineState;
typedef enum BoazHostKeySystem { BOAZ_KEY_WIDEVINE, BOAZ_KEY_PLAYREADY } BoazHostKeySystem;
/* document_start's answer: UTF-8 trusted app code, borrowed for the call, at most 128 KB. */
typedef void (*BoazHostScriptReceiver)(void* receiver, const char* script, size_t length);
/* What a person deleted from a profile's history: every visit of `urls`, and the visits in [begin, end), of
 * `range_urls` alone when `range_restricted`. Times are seconds since 1970, infinite when open; begin == end means no
 * range. Everything is borrowed for the call. */
typedef struct BoazHostHistoryDeletion {
  size_t size;
  const char* const* urls;
  size_t url_count;
  double begin;
  double end;
  int32_t range_restricted;
  const char* const* range_urls;
  size_t range_url_count;
} BoazHostHistoryDeletion;

typedef struct BoazHostCallbacks {
  size_t size;
  void* context;
  void (*page_event)(void* context, BoazHostPageEvent event,
                     const BoazHostPageState* state);
  BoazHostResult (*prepare_window)(void* context, BoazHostProfile profile, BoazHostWindowRole role, BoazHostWindowOptions* options);
  void (*window_created)(void* context, BoazHostWindow window,
                         void* window_context);
  void (*window_closed)(void* context, BoazHostWindow window);
  void (*shutdown_ready)(void* context);
  /* Borrowed ordered URL batch, copied before callback returns. */
  void (*external_urls)(void* context, const char* const* urls, size_t count);
  BoazHostDownloadVisitor download_changed;
  /* Untrusted intent; identities are derived from the current primary document. */
  void (*protected_media)(void* context, BoazHostPage page, uint64_t navigation,
      BoazHostProfile profile, BoazHostKeySystem key_system);
  /* Browser-validated focused document; receiver owns nonzero token and releases
   * it after leaving this callback. Zero document dismisses the prior offer.
   * Origin is borrowed; screen bounds are presentation data, never authority. */
  void (*password_focus)(void* context, BoazHostPage page, uint64_t sequence,
      BoazHostDocument document, const char* origin,
      double screen_x, double screen_y, double width, double height);
  /* Per-window docking: 0 right, 1 bottom, 2 left, 3 undocked.
   * Last dock side excludes undocked. UI notification; no API reentry. */
  void (*devtools_dock_changed)(void* context, BoazHostWindow window,
      int32_t current, int32_t last);
  /* Browser-validated successful submission. Own/release document token after
   * callback; strings are borrowed. Credentials must never be logged. */
  void (*password_submission)(void* context, BoazHostPage page, BoazHostDocument document,
      const char* source_origin, const char* document_origin,
      const char* username, size_t username_length, const char* password, size_t password_length);
  void (*extensions_changed)(void* context, BoazHostWindow window);
  /* macOS reopen intent, coalesced during startup. UI notification; no API reentry. */
  void (*reopen_requested)(void* context);
  /* Context menu Explain/Ask About This Page; selection is borrowed UTF-8, empty without one. UI notification; no API reentry. */
  void (*ask_about_page)(void* context, BoazHostPage page, const char* selection);
  /* Context menu command for a page; url and text (link text or page title, may be empty) are borrowed UTF-8.
   * Posted after the menu closes. UI notification; no API reentry. */
  void (*menu_command)(void* context, BoazHostPage page, BoazHostMenuCommand command, const char* url,
      const char* text);
  /* Optional. The page's main frame is about to commit a new http(s) document of `origin`, redirects followed. To run a
   * script in Boaz's world when that document starts, before it paints, call `receive` once before returning. The
   * script goes to that document's renderer, so it must say nothing about other sites. No API reentry. */
  void (*document_start)(void* context, BoazHostPage page, const char* origin,
      BoazHostScriptReceiver receive, void* receiver);
  /* Optional. Regular profiles only, and never history that expired by age. UI notification; no API reentry. */
  void (*history_deleted)(void* context, BoazHostProfile profile, const BoazHostHistoryDeletion* deletion);
} BoazHostCallbacks;

/* BoazHostExtensionVisitor flags. */
typedef enum BoazHostExtensionFlag {
  /* Pinned to the toolbar (Chromium's pinned list, shared with chrome://extensions). */
  BOAZ_EXTENSION_PINNED = 1u << 0,
  /* Pinning is set by policy and can't change. */
  BOAZ_EXTENSION_FORCE_PINNED = 1u << 1,
  /* Its action runs on the active page; otherwise a click shows its menu. */
  BOAZ_EXTENSION_ENABLED = 1u << 2,
  /* Asks for access to the active page's site (the toolbar's access request). */
  BOAZ_EXTENSION_REQUESTS_ACCESS = 1u << 3
} BoazHostExtensionFlag;
/* Enumeration values are borrowed for the visitor call. Visitors must copy
 * strings and must not reenter the API. The window's toolbar actions: pinned ones first in pinned order, then the
 * rest by name. */
typedef void (*BoazHostExtensionVisitor)(void* context, const char* extension_id,
                                        const char* name, uint32_t flags);

typedef void (*BoazHostHistoryVisitor)(void* context, int32_t entry_id,
    int32_t offset, const char* url, const char* title);

/* All calls and callbacks use Chromium's UI thread, also the AppKit main thread.
 * Handles are never reused during a process. Callbacks must not reenter the API.
 * PAGE_CLOSING and PAGE_VIEW_WILL_CHANGE are synchronous and permit only
 * native-view detachment. Other events wait until model mutation unwinds. */
/* png is Chromium's toolbar icon, badge drawn in, at 2x for a 26-point square. */
typedef void (*BoazHostExtensionMetadataVisitor)(void* context, const char* title, const char* badge,
    const uint8_t* png, size_t png_size);
/* The toolbar's access request on the active page: tooltip is Chromium's text, borrowed UTF-8; ids are the
 * requesting extensions. */
typedef void (*BoazHostExtensionAccessVisitor)(void* context, const char* tooltip,
    const char* const* extension_ids, size_t count);

/* Saved top-level site permissions: kind camera/microphone/notifications/location (0..3),
 * setting ask/allow/block/other (0..3). Origin is borrowed during visitor. */
typedef void (*BoazHostSitePermissionVisitor)(void* context, const char* origin,
    int32_t kind, int32_t setting, uint8_t can_reset, uint8_t embargoed,
    uint8_t has_accuracy_options, int32_t approximate_setting, int32_t precise_setting);

/* UTF-8 error is borrowed for the callback. Exactly once after an accepted request. */
typedef void (*BoazHostExtensionImportCompletion)(void* context, BoazHostResult result, const char* error);

typedef struct BoazHostAPI {
  size_t size;
  uint32_t version;
  BoazHostResult (*set_callbacks)(const BoazHostCallbacks* callbacks);
  BoazHostResult (*create_window)(const BoazHostWindowOptions* options,
                                  BoazHostWindow* window);
  BoazHostResult (*create_page)(BoazHostWindow window, const char* url,
                                BoazHostPage* page);
  BoazHostResult (*navigate)(BoazHostPage page, const char* url);
  BoazHostResult (*go_back)(BoazHostPage page);
  BoazHostResult (*go_forward)(BoazHostPage page);
  BoazHostResult (*reload)(BoazHostPage page);
  BoazHostResult (*activate_page)(BoazHostPage page, uint8_t focus);
  /* Borrowed NSView. Detach on PAGE_CLOSING or PAGE_VIEW_WILL_CHANGE. */
  BoazHostResult (*get_native_view)(BoazHostPage page, void** native_nsview);
  BoazHostResult (*close_page)(BoazHostPage page);
  BoazHostResult (*close_window)(BoazHostWindow window);
  BoazHostResult (*request_shutdown)(void);
  BoazHostResult (*enumerate_extensions)(BoazHostWindow window,
      BoazHostExtensionVisitor visitor, void* context);
  /* Invoke only from real user activation. Anchor is a borrowed NSView in this
   * window; bounds use its local coordinates. Expected page must be active. */
  BoazHostResult (*invoke_extension)(BoazHostWindow window, BoazHostPage page,
      const char* extension_id, void* anchor_nsview,
      int32_t x, int32_t y, int32_t width, int32_t height);
  /* Capture before authentication. Accepted execution consumes the opaque document token.
   * Function source must be trusted app code; arguments are a JSON dictionary.
   * Return OK promises one completion before shutdown_ready, including failure.
   * Other immediate return values promise no completion. */
  BoazHostResult (*capture_document)(BoazHostPage page, BoazHostDocument* document);
  BoazHostResult (*release_document)(BoazHostPage page, BoazHostDocument document);
  BoazHostResult (*execute_trusted)(BoazHostPage page, BoazHostDocument document,
      const char* function_utf8, size_t function_length,
      const char* arguments_json, size_t arguments_length,
      BoazHostScriptCompletion completion, void* context);
  /* Layout is Chromium model state. Attach the outer native views for its
   * foreground pages; native attachment/hiding owns renderer visibility. */
  BoazHostResult (*get_window_layout)(BoazHostWindow window, BoazHostWindowLayout* layout);
  BoazHostResult (*set_split)(BoazHostWindow window, BoazHostPage first,
      BoazHostPage second, uint8_t vertical, double first_ratio);
  BoazHostResult (*clear_split)(BoazHostWindow window);
  /* Accepted requests complete once asynchronously before shutdown_ready. A private request returns the
   * off-the-record session of the prepared profile `identifier` names, one per profile, as Chrome's incognito;
   * it ends when its last window closes or when it is released. */
  BoazHostResult (*prepare_profile)(const char* identifier, uint8_t is_private,
      BoazHostProfileCompletion completion, void* context);
  BoazHostResult (*create_profile_window)(BoazHostProfile profile,
      const BoazHostWindowOptions* options, BoazHostWindow* window);
  BoazHostResult (*release_profile)(BoazHostProfile profile);
  BoazHostResult (*set_audio_muted)(BoazHostPage page, uint8_t muted);
  BoazHostResult (*get_zoom_factor)(BoazHostPage page, double* factor);
  BoazHostResult (*set_zoom_factor)(BoazHostPage page, double factor);
  BoazHostResult (*find_text)(BoazHostPage page, const char* text, uint8_t forward);
  BoazHostResult (*stop_find)(BoazHostPage page);
  BoazHostResult (*stop_loading)(BoazHostPage page);
  BoazHostResult (*enumerate_history)(BoazHostPage page, BoazHostHistoryVisitor visitor, void* context);
  BoazHostResult (*go_to_history_entry)(BoazHostPage page, int32_t entry_id);
  BoazHostResult (*is_busy_for_residency)(BoazHostPage page, uint8_t* busy);
  BoazHostResult (*show_devtools)(BoazHostPage page, BoazHostDevToolsAction action);
  /* Captures one validated document and its browser-authoritative origin atomically.
   * Supply a 2048-byte origin buffer. Failure clears outputs and retains no token.
   * Success uses the same single-use execution/release contract as capture_document. */
  BoazHostResult (*capture_document_origin)(BoazHostPage page, BoazHostDocument* document,
                                          char* origin, size_t capacity);
  /* Request must be nonzero; max dimensions <=2048, area <=2097152 pixels.
   * Captures only visible surfaces. Synchronous rejection produces no callback. */
  BoazHostResult (*capture_visible)(BoazHostPage page, uint64_t request,
      int32_t width, int32_t height, BoazHostCaptureCompletion completion, void* context);
  BoazHostResult (*cancel_capture)(BoazHostPage page, uint64_t request);
  /* A null viewport clears native overrides. Accepted operations complete once on UI. */
  BoazHostResult (*apply_viewport)(BoazHostPage page, const BoazHostViewport* viewport,
      uint64_t request, BoazHostEmulationCompletion completion, void* context);
  BoazHostResult (*get_user_agent_defaults)(BoazHostPage page, BoazHostUserAgentVisitor visitor, void* context);
  /* Null user_agent resets defaults. Custom values suppress Client Hints. */
  BoazHostResult (*apply_user_agent)(BoazHostPage page, const char* user_agent, size_t length,
      uint64_t request, BoazHostEmulationCompletion completion, void* context);
  BoazHostResult (*enumerate_downloads)(BoazHostProfile profile, BoazHostDownloadVisitor visitor, void* context);
  /* Actions require explicit user activation; no dangerous-download override. */
  BoazHostResult (*download_action)(BoazHostProfile profile, uint64_t download, BoazHostDownloadAction action);
  /* Opens the native print dialog; OK means accepted, not printed. */
  BoazHostResult (*print_page)(BoazHostPage page);
  /* Update before closing the last Chromium page. Does not close a window. */
  BoazHostResult (*set_external_tab_count)(BoazHostWindow window, uint32_t count);
  /* PDF bytes use capture status, max 32 MiB, 30-second deadline. Cancellation
   * stops delivery; Chromium may finish the underlying print job afterward. */
  BoazHostResult (*capture_pdf)(BoazHostPage page, uint64_t request,
      BoazHostCaptureCompletion completion, void* context);
  BoazHostResult (*cancel_pdf)(BoazHostPage page, uint64_t request);
  /* Null media resets all media and vision overrides. */
  BoazHostResult (*apply_media)(BoazHostPage page, const BoazHostMedia* media,
      uint64_t request, BoazHostEmulationCompletion completion, void* context);
  /* Profile resource caches only; cookies and Cache Storage remain intact. */
  BoazHostResult (*clear_cache)(BoazHostProfile profile, uint64_t request,
      BoazHostCacheCompletion completion, void* context);
  BoazHostResult (*reload_from_origin)(BoazHostPage page);
  BoazHostResult (*apply_network)(BoazHostPage page, const BoazHostNetwork* network,
      uint64_t request, BoazHostEmulationCompletion completion, void* context);
  BoazHostResult (*apply_cpu)(BoazHostPage page, double rate,
      uint64_t request, BoazHostEmulationCompletion completion, void* context);
  BoazHostResult (*apply_sensors)(BoazHostPage page, const BoazHostSensors* sensors,
      uint64_t request, BoazHostEmulationCompletion completion, void* context);
  BoazHostResult (*set_javascript_disabled)(BoazHostPage page, uint8_t disabled);
  /* No credentials are exposed by this synchronous status visitor. */
  BoazHostResult (*automation_status)(BoazHostAutomationVisitor visitor, void* context);
  /* Full currently laid-out document, PNG, <=32 MiB and <=32 Mi pixels.
   * Accepted failure/timeout detaches emulation; BUSY rejection preserves it. */
  BoazHostResult (*capture_full_page)(BoazHostPage page, uint64_t request,
      BoazHostCaptureCompletion completion, void* context);
  BoazHostResult (*cancel_full_page)(BoazHostPage page, uint64_t request);
  /* Browser-selected focused frame; no caller-supplied frame identity. */
  BoazHostResult (*capture_focused_document_origin)(BoazHostPage page, BoazHostDocument* document,
      char* origin, size_t capacity);
  /* Independent single-use token for the exact same validated document. */
  BoazHostResult (*clone_document)(BoazHostPage page, BoazHostDocument document, BoazHostDocument* clone);
  BoazHostResult (*set_devtools_dock_preferences)(BoazHostWindow window,
      int32_t current, int32_t last);
  BoazHostResult (*extension_metadata)(BoazHostWindow window, BoazHostPage page,
      const char* id, BoazHostExtensionMetadataVisitor visitor, void* context);
  BoazHostResult (*toggle_picture_in_picture)(BoazHostPage page);
  BoazHostResult (*enumerate_site_permissions)(BoazHostPage page, uint64_t navigation,
      BoazHostSitePermissionVisitor visitor, void* context);
  BoazHostResult (*reset_site_permission)(BoazHostPage page, uint64_t navigation, int32_t kind);
  BoazHostResult (*set_automatic_picture_in_picture_enabled)(uint8_t enabled);
  /* Accepted preparation completes once on UI thread, including shutdown cancellation. */
  BoazHostResult (*prepare_blocking_assets)(const char* absolute_directory,
      BoazHostBlockingCompletion completion, void* context);
  /* JSON array of canonical schemeful sites. Enabled requires prepared assets. */
  BoazHostResult (*configure_profile_blocking)(BoazHostProfile profile, uint8_t enabled,
      const char* exception_sites_json);
  /* Input is copied before return. Invalid or expired cookies count as rejected.
   * Accepted imports complete once on UI thread; rejection produces no callback. */
  BoazHostResult (*import_cookies)(BoazHostProfile profile, const BoazHostCookie* cookies,
      size_t count, uint64_t request, BoazHostCookieImportCompletion completion, void* context);
  /* Version is NUL-terminated and empty unless READY; capacity must fit 64 bytes. */
  BoazHostResult (*widevine_status)(BoazHostWidevineState* state, char* version, size_t capacity);
  /* Shows the context menu's Explain/Ask About This Page item (ask_about_page). Off until set. */
  BoazHostResult (*set_page_assistant_enabled)(uint8_t enabled);
  /* Replaces the context menu's rebindable shortcuts; a command left out shows none. Input is copied. */
  BoazHostResult (*set_menu_shortcuts)(const BoazHostMenuShortcut* shortcuts, size_t count);
  /* Makes this engine the default search provider of every prepared profile, now and later, so the context menu's
   * selection search uses it. url_template is an http(s) URL with {searchTerms} where the query goes. Input is copied. */
  BoazHostResult (*set_default_search_provider)(const char* name, const char* keyword, const char* url_template);
  /* Chromium's pinned toolbar list; profile-wide, as in chrome://extensions. */
  BoazHostResult (*set_extension_pinned)(BoazHostWindow window, const char* extension_id, uint8_t pinned);
  /* Chromium's menu for an extension (Options, site access, Pin, Remove, Inspect popup, Manage extension), shown
   * after this returns below the anchor (a borrowed NSView in this window; bounds in its local coordinates).
   * Invoke only from real user activation. */
  BoazHostResult (*show_extension_menu)(BoazHostWindow window, BoazHostPage page, const char* extension_id,
      void* anchor_nsview, int32_t x, int32_t y, int32_t width, int32_t height);
  /* No visitor call when nothing asks. */
  BoazHostResult (*extension_access_request)(BoazHostWindow window, BoazHostPage page,
      BoazHostExtensionAccessVisitor visitor, void* context);
  /* Grants the active page's site to the requesting extensions; Chromium then offers to reload. User activation only. */
  BoazHostResult (*grant_extension_access_request)(BoazHostWindow window, BoazHostPage page);
  BoazHostResult (*close_extension_side_panel)(BoazHostWindow window);
  /* Host windows may share one NSWindow, one per profile, taking turns in it. Brings `window` in front of the others
   * sharing its NSWindow: it alone reports active and visible, sets the title, and moves, orders or resizes the
   * NSWindow when Chromium asks. A window created on an NSWindow that already has a host window starts behind. */
  BoazHostResult (*bring_window_forward)(BoazHostWindow window);
  /* Freezes a hidden page (Chromium's page lifecycle: its tasks stop, its DOM stays) or thaws it; showing a page
   * thaws it. UNAVAILABLE while the page is visible. */
  BoazHostResult (*set_page_frozen)(BoazHostPage page, uint8_t frozen);
  /* Writes an http(s) page's primary document, as presented, as MHTML to absolute_path (UTF-8, ".mhtml", in an
   * existing directory; an existing file is replaced). Thaw a frozen page first. Accepted requests complete once on
   * the UI thread, 30-second deadline; a failure may leave a partial file for the caller to remove. */
  BoazHostResult (*save_mhtml)(BoazHostPage page, uint64_t request, const char* absolute_path,
      BoazHostFileCompletion completion, void* context);
  /* Where the primary document is scrolled, from its layout rather than page script, so it also reads a loaded MHTML
   * archive (scripts off). Accepted requests complete once on the UI thread, 5-second deadline. */
  BoazHostResult (*read_scroll_position)(BoazHostPage page, uint64_t request,
      BoazHostScrollCompletion completion, void* context);
  /* Exits without waiting on before-unload, downloads, or a prompt. */
  BoazHostResult (*force_shutdown)(void);
  /* Reinstall a verified store extension into this regular profile; existing installs are left alone. */
  BoazHostResult (*import_store_extension)(BoazHostProfile profile, const char* extension_id, uint8_t enabled,
      BoazHostExtensionImportCompletion completion, void* context);
} BoazHostAPI;

/* Called once by the prototype host after its isolated profile is ready.
 * The table remains valid through shutdown_ready. No production profile opens. */
typedef BoazHostResult (*BoazNativeUIStart)(const BoazHostAPI* api);

#ifdef __cplusplus
}
#endif

#endif
