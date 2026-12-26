#include "native_extension_store_dialogs.h"
#include "native_extension_import.h"
#include "native_extension_prompt.h"
#include "native_extension_dialogs.h"
#include "extension_optional_permissions.h"
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <algorithm>
#include <map>
#include <array>
#include "base/logging.h"
#include <limits>
#include <optional>
#include <string_view>
#include <utility>
#include "bootstrap.h"
#include "adblock_engine.h"
#include "adblock_profile_state.h"
#include "base/task/thread_pool.h"
#include <cstring>
#include "launch.h"
#include "base/path_service.h"
#include "chrome/browser/external_protocol/external_protocol_handler.h"
#include "chrome/common/chrome_paths.h"
#include "boaz_host.h"
#include "native_window.h"
#include "native_profiles.h"
#include "native_cookie_import.h"
#include "native_widevine.h"
#include "native_automation.h"
#include "chrome/browser/browser_process.h"
#include "chrome/common/pref_names.h"
#include "components/prefs/pref_service.h"
#include "extension_actions.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/extension_action_manager.h"
#include "extensions/common/extension.h"
#include "components/tabs/public/tab_interface.h"
#include "content/public/browser/web_contents.h"
#include "ui/gfx/geometry/rect.h"
#include "tab_registry.h"
#include "base/auto_reset.h"
#include "base/check.h"
#include "base/check_op.h"
#include "base/json/json_reader.h"
#include "base/json/json_writer.h"
#include "base/strings/string_util.h"
#include "base/strings/utf_string_conversions.h"
#include "base/command_line.h"
#include "base/compiler_specific.h"
#include "base/files/file_util.h"
#include "base/functional/bind.h"
#include "base/memory/weak_ptr.h"
#include "base/memory/raw_ptr.h"
#include "base/no_destructor.h"
#include "base/task/single_thread_task_runner.h"
#include "base/time/time.h"
#include "chrome/browser/chrome_browser_main_extra_parts.h"
#include "chrome/browser/lifetime/application_lifetime.h"
#include "chrome/browser/profiles/profile.h"
#include "chrome/browser/profiles/keep_alive/scoped_profile_keep_alive.h"
#include "chrome/browser/profiles/keep_alive/profile_keep_alive_types.h"
#include "chrome/browser/ui/browser.h"
#include "chrome/browser/ui/browser_window/public/create_browser_window.h"
#include "chrome/browser/ui/browser_window.h"
#include "chrome/browser/ui/unload_controller.h"
#include "components/input/native_web_keyboard_event.h"
#include "components/keep_alive_registry/keep_alive_types.h"
#include "components/keep_alive_registry/scoped_keep_alive.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/render_frame_host.h"
#include "chrome/app/chrome_command_ids.h"
#include "context_menu_style.h"
#include "url/gurl.h"
#include "chrome/browser/profiles/profile_manager.h"
#include "chrome/browser/search_engines/template_url_service_factory.h"
#include "chrome/browser/ui/tab_contents/core_tab_helper.h"
#include "components/lens/lens_entrypoints.h"
#include "components/search_engines/template_url.h"
#include "components/search_engines/template_url_data.h"
#include "components/search_engines/template_url_data_util.h"
#include "components/search_engines/template_url_service.h"
#include "components/viz/common/frame_sinks/copy_output_result.h"
#include "content/public/browser/render_widget_host_view.h"
#include "third_party/search_engines_data/resources/definitions/prepopulated_engines.h"
#include "third_party/skia/include/core/SkBitmap.h"
#include "ui/gfx/image/image.h"

namespace boaz {
namespace {
constexpr char kProfiles[] = "/Volumes/BoazBuild/cef/direct/profiles";
constexpr char kLibrary[] = "/Volumes/BoazBuild/cef/direct/ui/libBoazNativeUI.dylib";
struct Window {
  base::WeakPtr<BrowserWindowInterface> browser;
  BoazHostWindowOptions options;
  base::CallbackListSubscription cancelled;
  std::unique_ptr<NativeExtensionActions> actions;
  std::unique_ptr<NativeGlobalErrors> global_errors;
  base::CallbackListSubscription closing;
  uint32_t external_tab_count = 0;
  bool explicit_close = false;
};
struct BlockingPreparation {
  uint64_t id;
  BoazHostBlockingCompletion completion;
  raw_ptr<void> context;
};
// Boaz's search engine (set_default_search_provider).
struct SearchProvider {
  std::u16string name;
  std::u16string keyword;
  std::string url;
};
struct State {
  raw_ptr<Profile> profile = nullptr;
  base::FilePath profile_path;
  std::unique_ptr<ScopedProfileKeepAlive> profile_keep_alive;
  std::unique_ptr<ScopedKeepAlive> process_keep_alive;
  std::unique_ptr<TabRegistry> tabs;
  BoazHostCallbacks callbacks{};
  raw_ptr<const BoazHostWindowOptions> pending = nullptr;
  std::map<BoazHostWindow, Window> windows;
  std::shared_ptr<const AdblockEngine> blocking_engine;
  std::optional<BlockingPreparation> blocking_preparation;
  uint64_t blocking_request_id = 0;
  uint64_t pending_scripts = 0;
  uint64_t pending_captures = 0;
  std::unique_ptr<NativeAutomation> automation;
  bool automation_requested = false;
  uint64_t pending_emulations = 0;
  uint64_t pending_cache_clears = 0;
  uint64_t pending_cookie_imports = 0;
  uint64_t pending_extension_imports = 0;
  uint64_t pending_profiles = 0;
  bool automatic_picture_in_picture_enabled = false;
  bool page_assistant_enabled = false;
  std::optional<SearchProvider> search_provider;
  std::vector<base::CallbackListSubscription> search_provider_loads;
  bool exit_started = false;
  std::unique_ptr<NativeProfiles> profiles;
  bool in_callback = false;
  bool exit_requested = false;
  bool exit_forced = false;
  bool finished = false;
  bool cleanup_pending = false;
  std::optional<std::array<uint64_t, 8>> shutdown_diagnostic;
};
State* state = nullptr;
bool pending_native_reopen = false;
auto& PendingExternalURLs() {
  static base::NoDestructor<std::vector<std::vector<std::string>>> urls;
  return *urls;
}
BoazHostResult Check() {
  if (!content::BrowserThread::CurrentlyOn(content::BrowserThread::UI))
    return BOAZ_HOST_WRONG_THREAD;
  if (!state || !state->tabs || state->in_callback) return BOAZ_HOST_UNAVAILABLE;
  if (state->finished) return BOAZ_HOST_CLOSING;
  return BOAZ_HOST_OK;
}
template <typename F> auto Notify(F callback) {
  base::AutoReset<bool> guard(&state->in_callback, true);
  return callback();
}
// Makes Boaz's search engine the profile's default search provider. Off-the-record profiles use their original
// profile's.
void ApplySearchProvider(Profile* profile) {
  if (!state || !state->search_provider || !profile) return;
  auto* service = TemplateURLServiceFactory::GetForProfile(profile);
  if (!service) return;
  if (!service->loaded()) {
    state->search_provider_loads.push_back(
        service->RegisterOnLoadedCallback(base::BindOnce(&ApplySearchProvider, base::Unretained(profile))));
    service->Load();
    return;
  }
  const auto& wanted = *state->search_provider;
  // Chromium's own engine for the keyword (duckduckgo.com, google.com, ...) when it has one.
  TemplateURL* provider = service->GetTemplateURLForKeyword(wanted.keyword);
  if (!provider) {
    TemplateURLData data;
    data.SetShortName(wanted.name);
    data.SetKeyword(wanted.keyword);
    data.SetURL(wanted.url);
    provider = service->Add(std::make_unique<TemplateURL>(data));
  }
  if (provider && provider != service->GetDefaultSearchProvider() && service->CanMakeDefault(provider))
    service->SetUserSelectedDefaultSearchProvider(provider);
}
void DeliverNativeReopen() {
  if (!state || !state->callbacks.reopen_requested) return;
  if (!std::exchange(pending_native_reopen, false) || state->finished || state->exit_requested) return;
  Notify([&] { state->callbacks.reopen_requested(state->callbacks.context); });
}
void DeliverExternalURLs() {
  if (!state || state->finished || !state->callbacks.external_urls) return;
  auto batches = std::exchange(PendingExternalURLs(), {});
  for (const auto& batch : batches) {
    std::vector<const char*> values;
    values.reserve(batch.size());
    for (const auto& url : batch) values.push_back(url.c_str());
    Notify([&] { state->callbacks.external_urls(state->callbacks.context,
        values.data(), values.size()); });
  }
}
bool ValidOptions(const BoazHostWindowOptions* o) {
  if (!o || o->size < sizeof(*o) || !o->native_nswindow || !o->context ||
      !o->content_view || !o->address_field || !o->focus_address ||
      !o->focus_toolbar || !o->handle_key || !o->exclusive_access_notice) return false;
  NSWindow* window = (__bridge NSWindow*)o->native_nswindow;
  return Notify([&] {
    NSView* view = (__bridge NSView*)o->content_view(o->context);
    NSTextField* field = (__bridge NSTextField*)o->address_field(o->context);
    return [window isKindOfClass:[NSWindow class]] && view.window == window &&
        [field isKindOfClass:[NSTextField class]] && (!field.window || field.window == window);
  });
}
void StartShutdownIfReady() {
  if (!state->exit_requested || state->exit_started || PendingNativeExtensionPrompts() || PendingNativeExtensionStoreDialogs() || PendingNativeOptionalPermissionPrompts()) return;
  state->exit_started = true;
  chrome::AttemptExit();
}
void FinishIfDrained() {
  if (state->exit_requested || state->shutdown_diagnostic) {
    const std::array<uint64_t, 8> values = {
        state->exit_requested, state->windows.size(), state->pending_scripts,
        state->pending_captures, state->pending_emulations,
        state->pending_cache_clears, state->pending_profiles, state->finished};
    if (state->shutdown_diagnostic != values) {
      state->shutdown_diagnostic = values;
      LOG(INFO) << "Boaz shutdown drain: requested=" << values[0]
                << " windows=" << values[1] << " scripts=" << values[2]
                << " captures=" << values[3] << " emulations=" << values[4]
                << " cache_clears=" << values[5] << " profiles=" << values[6]
                << " finished=" << values[7];
    }
  }
  if (!state->exit_requested || !state->windows.empty() ||
      state->pending_scripts || state->pending_captures || state->pending_emulations || state->pending_cache_clears || state->pending_cookie_imports || state->pending_extension_imports || state->pending_profiles || PendingNativeExtensionPrompts() || PendingNativeExtensionStoreDialogs() || PendingNativeOptionalPermissionPrompts() || state->finished) return;
  state->finished = true;
  if (state->automation) state->automation->Stop();
  Notify([] { state->callbacks.shutdown_ready(state->callbacks.context); });
  // Swift queues its cleanup on this same main dispatch queue first.
  state->cleanup_pending = true;
  dispatch_async(dispatch_get_main_queue(), ^{
    CHECK(state);
    state->cleanup_pending = false;
    state->profiles.reset();
    state->profile = nullptr;
    state->profile_keep_alive.reset();
    state->process_keep_alive.reset();
  });
}
void VisitDownload(BoazHostProfile profile, const NativeDownloads::Snapshot& item,
    BoazHostDownloadVisitor visitor, void* context) {
  BoazHostDownloadState status;
  switch (item.state) {
    case NativeDownloads::State::kInProgress: status = BOAZ_DOWNLOAD_PROGRESS; break;
    case NativeDownloads::State::kComplete: status = BOAZ_DOWNLOAD_COMPLETE; break;
    case NativeDownloads::State::kCancelled: status = BOAZ_DOWNLOAD_CANCELLED; break;
    case NativeDownloads::State::kInterrupted: status = BOAZ_DOWNLOAD_INTERRUPTED; break;
  }
  const BoazHostDownload snapshot{item.id, item.filename.c_str(), item.received, item.total,
      status, item.interrupt_reason, item.danger_type, item.paused, item.can_resume, item.dangerous, item.removed};
  Notify([&] { visitor(context, profile, &snapshot); });
}
BoazHostResult EnumerateDownloads(BoazHostProfile profile, BoazHostDownloadVisitor visitor, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!visitor) return BOAZ_HOST_INVALID_ARGUMENT;
  auto* downloads = state->profiles ? state->profiles->Downloads(profile) : nullptr;
  if (!downloads) return BOAZ_HOST_INVALID_HANDLE;
  const auto snapshots = downloads->Snapshots();
  for (const auto& item : snapshots) VisitDownload(profile, item, visitor, context);
  return BOAZ_HOST_OK;
}
BoazHostResult DownloadAction(BoazHostProfile profile, uint64_t id, BoazHostDownloadAction action) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  auto* downloads = state->profiles ? state->profiles->Downloads(profile) : nullptr;
  if (!downloads) return BOAZ_HOST_INVALID_HANDLE;
  NativeDownloads::Action value;
  switch (action) {
    case BOAZ_DOWNLOAD_PAUSE: value = NativeDownloads::Action::kPause; break;
    case BOAZ_DOWNLOAD_RESUME: value = NativeDownloads::Action::kResume; break;
    case BOAZ_DOWNLOAD_CANCEL: value = NativeDownloads::Action::kCancel; break;
    default: return BOAZ_HOST_INVALID_ARGUMENT;
  }
  return downloads->Perform(id, value);
}
BoazHostResult SetCallbacks(const BoazHostCallbacks* callbacks) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (state->callbacks.page_event) return BOAZ_HOST_UNAVAILABLE;
  if (!callbacks || callbacks->size < sizeof(*callbacks) || !callbacks->page_event ||
      !callbacks->prepare_window || !callbacks->window_created ||
      !callbacks->window_closed || !callbacks->shutdown_ready) return BOAZ_HOST_INVALID_ARGUMENT;
  state->callbacks = *callbacks;
  state->profiles->SetDownloadObserver(base::BindRepeating(
      [](BoazHostProfile profile, NativeDownloads::Snapshot item) {
        if (state && state->callbacks.download_changed)
          VisitDownload(profile, item, state->callbacks.download_changed, state->callbacks.context);
      }));
  state->profiles->SetHistoryObserver(base::BindRepeating(
      [](BoazHostProfile profile, NativeHistory::Deletion deletion) {
        if (!state || !state->callbacks.history_deleted) return;
        const auto pointers = [](const std::vector<std::string>& strings) {
          std::vector<const char*> result;
          for (const auto& string : strings) result.push_back(string.c_str());
          return result;
        };
        const auto urls = pointers(deletion.urls), range_urls = pointers(deletion.range_urls);
        // InSecondsFSinceUnixEpoch makes the null time 0, which here is the start of all time.
        const double begin = deletion.begin.is_null() && deletion.end != deletion.begin
            ? -std::numeric_limits<double>::infinity() : deletion.begin.InSecondsFSinceUnixEpoch();
        const double end = deletion.end.is_max()
            ? std::numeric_limits<double>::infinity() : deletion.end.InSecondsFSinceUnixEpoch();
        const BoazHostHistoryDeletion item{sizeof(BoazHostHistoryDeletion), urls.data(), urls.size(), begin, end,
            deletion.range_restricted, range_urls.data(), range_urls.size()};
        Notify([&] { state->callbacks.history_deleted(state->callbacks.context, profile, &item); });
      }));
  BoazHostCallbacks proxy = *callbacks;
  proxy.context = state;
  proxy.page_event = [](void*, BoazHostPageEvent event, const BoazHostPageState* page) {
    Notify([&] { state->callbacks.page_event(state->callbacks.context, event, page); });
  };
  if (callbacks->password_focus) {
    proxy.password_focus = [](void*, BoazHostPage page, uint64_t sequence,
        BoazHostDocument document, const char* origin, double x, double y, double width, double height) {
      Notify([&] { state->callbacks.password_focus(state->callbacks.context,
          page, sequence, document, origin, x, y, width, height); });
    };
  }
  if (callbacks->devtools_dock_changed) {
    proxy.devtools_dock_changed = [](void*, BoazHostWindow window, int32_t current, int32_t last) {
      Notify([&] { state->callbacks.devtools_dock_changed(state->callbacks.context, window, current, last); });
    };
  }
  if (callbacks->password_submission) {
    proxy.password_submission = [](void*, BoazHostPage page, BoazHostDocument document,
        const char* source, const char* destination, const char* username, size_t username_length,
        const char* password, size_t password_length) {
      Notify([&] { state->callbacks.password_submission(state->callbacks.context, page, document,
          source, destination, username, username_length, password, password_length); });
    };
  }
  if (callbacks->document_start) {
    proxy.document_start = [](void*, BoazHostPage page, const char* origin,
        BoazHostScriptReceiver receive, void* receiver) {
      Notify([&] { state->callbacks.document_start(state->callbacks.context, page, origin, receive, receiver); });
    };
  }
  proxy.window_closed = [](void*, BoazHostWindow window) {
    Notify([&] { state->callbacks.window_closed(state->callbacks.context, window); });
    state->windows.erase(window);
    FinishIfDrained();
  };
  auto result = state->tabs->SetCallbacks(&proxy);
  if (result == BOAZ_HOST_OK) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&DeliverExternalURLs));
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&DeliverNativeReopen));
  }
  return result;
}
BoazHostResult CreateWindowWithProfile(Profile* profile, const BoazHostWindowOptions* options, BoazHostWindow* output) {
  if (output) *output = 0;
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!profile || !output || !ValidOptions(options)) return BOAZ_HOST_INVALID_ARGUMENT;
  if (state->pending || !state->callbacks.page_event || state->exit_requested)
    return BOAZ_HOST_UNAVAILABLE;
  base::AutoReset<raw_ptr<const BoazHostWindowOptions>> pending(
      &state->pending, raw_ptr<const BoazHostWindowOptions>(options));
  BrowserWindowCreateParams params(profile, true);
  params.omit_from_session_restore = true;
  params.should_trigger_session_restore = false;
  BrowserWindowInterface* browser = ::CreateBrowserWindow(std::move(params));
  CHECK(browser);
  for (const auto& [id, window] : state->windows) {
    if (window.browser.get() == browser) { *output = id; return BOAZ_HOST_OK; }
  }
  CHECK(false) << "Native browser factory did not register its window";
}
BoazHostResult CreateWindow(const BoazHostWindowOptions* options, BoazHostWindow* output) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return CreateWindowWithProfile(state->profile.get(), options, output);
}
BoazHostResult PrepareProfile(const char* identifier, uint8_t is_private,
    BoazHostProfileCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!identifier || !completion || is_private > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  if (state->exit_requested || !state->profiles) return BOAZ_HOST_CLOSING;
  CHECK_LT(state->pending_profiles, std::numeric_limits<uint64_t>::max());
  ++state->pending_profiles;
  state->profiles->Acquire(identifier, is_private != 0, base::BindOnce(
      [](BoazHostProfileCompletion completion, void* context,
         BoazHostResult result, BoazHostProfile profile) {
        if (state->exit_requested && result == BOAZ_HOST_OK) {
          state->profiles->Release(profile);
          result = BOAZ_HOST_CLOSING;
          profile = 0;
        }
        if (result == BOAZ_HOST_OK) ApplySearchProvider(state->profiles->Resolve(profile));
        Notify([&] { completion(context, result, profile); });
        CHECK_GT(state->pending_profiles, 0u);
        --state->pending_profiles;
        FinishIfDrained();
      }, completion, context));
  return BOAZ_HOST_OK;
}
BoazHostResult CreateProfileWindow(BoazHostProfile profile,
    const BoazHostWindowOptions* options, BoazHostWindow* output) {
  if (output) *output = 0;
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  Profile* resolved = state->profiles ? state->profiles->Resolve(profile) : nullptr;
  if (!resolved) return BOAZ_HOST_INVALID_HANDLE;
  return CreateWindowWithProfile(resolved, options, output);
}
BoazHostResult ReleaseProfile(BoazHostProfile profile) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (state->pending_profiles) return BOAZ_HOST_UNAVAILABLE;
  if (!state->profiles) return BOAZ_HOST_INVALID_HANDLE;
  // Already-destroyed private OTR entries resolve to null; still forward to Release() so the handle is erased.
  if (Profile* resolved = state->profiles->Resolve(profile)) {
    for (const auto& [id, window] : state->windows)
      if (window.browser && window.browser->GetProfile() == resolved) return BOAZ_HOST_UNAVAILABLE;
  }
  return state->profiles->Release(profile);
}
BoazHostResult ClearCache(BoazHostProfile profile, uint64_t request,
    BoazHostCacheCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion || !state->profiles) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_cache_clears, std::numeric_limits<uint64_t>::max());
  ++state->pending_cache_clears;
  auto result = state->profiles->ClearCache(profile, base::BindOnce(
      [](BoazHostProfile profile, uint64_t request, BoazHostCacheCompletion completion,
         void* context, NativeCacheClearer::Result result) {
        CHECK(state);
        Notify([&] { completion(context, profile, request,
            result == NativeCacheClearer::Result::kSuccess ? BOAZ_CACHE_SUCCESS : BOAZ_CACHE_FAILED); });
        CHECK_GT(state->pending_cache_clears, 0u);
        --state->pending_cache_clears;
        FinishIfDrained();
      }, profile, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_cache_clears;
  return result;
}
BoazHostResult ImportCookies(BoazHostProfile profile, const BoazHostCookie* cookies, size_t count,
    uint64_t request, BoazHostCookieImportCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion || (count && !cookies) || count > std::numeric_limits<uint32_t>::max())
    return BOAZ_HOST_INVALID_ARGUMENT;
  if (state->exit_requested || !state->profiles) return BOAZ_HOST_CLOSING;
  Profile* resolved = state->profiles->Resolve(profile);
  if (!resolved) return BOAZ_HOST_INVALID_HANDLE;
  CHECK_LT(state->pending_cookie_imports, std::numeric_limits<uint64_t>::max());
  ++state->pending_cookie_imports;
  ImportNativeCookies(resolved, cookies, count, base::BindOnce(
      [](uint64_t request, BoazHostCookieImportCompletion completion, void* context,
         uint32_t imported, uint32_t rejected) {
        CHECK(state);
        Notify([&] { completion(context, request, BOAZ_HOST_OK, imported, rejected); });
        CHECK_GT(state->pending_cookie_imports, 0u);
        --state->pending_cookie_imports;
        FinishIfDrained();
      }, request, completion, context));
  return BOAZ_HOST_OK;
}
BoazHostResult SetExternalTabCount(BoazHostWindow id, uint32_t count) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  auto it = state->windows.find(id);
  if (it == state->windows.end() || !it->second.browser) return BOAZ_HOST_INVALID_HANDLE;
  it->second.external_tab_count = count;
  return BOAZ_HOST_OK;
}
BoazHostResult CloseWindow(BoazHostWindow id) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  auto it = state->windows.find(id);
  if (it == state->windows.end() || !it->second.browser) return BOAZ_HOST_INVALID_HANDLE;
  it->second.explicit_close = true;
  UnloadController::From(it->second.browser.get())->OnWindowClosing();
  return BOAZ_HOST_OK;
}
BoazHostResult BringWindowForward(BoazHostWindow id) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  auto it = state->windows.find(id);
  if (it == state->windows.end() || !it->second.browser) return BOAZ_HOST_INVALID_HANDLE;
  const void* shared = it->second.options.native_nswindow;
  for (auto& [other, window] : state->windows)
    if (window.browser && window.options.native_nswindow == shared)
      SetNativeBrowserWindowInFront(window.browser->GetWindow(), other == id);
  if (it->second.global_errors) it->second.global_errors->ShowPending();
  return BOAZ_HOST_OK;
}
BoazHostResult ForceShutdown() {
  LOG(INFO) << "Boaz shutdown forced";
  if (auto r = Check(); r != BOAZ_HOST_OK) {
    LOG(INFO) << "Boaz shutdown rejected: result=" << static_cast<int>(r);
    return r;
  }
  if (state->exit_forced) {
    FinishIfDrained();
    return BOAZ_HOST_OK;
  }
  state->exit_forced = true;
  state->exit_requested = true;
  state->exit_started = true;
  if (auto pending = std::exchange(state->blocking_preparation, std::nullopt))
    Notify([&] { pending->completion(pending->context, BOAZ_HOST_CLOSING); });
  CancelNativeOptionalPermissionPrompts();
  CancelNativeExtensionPrompts();
  CancelNativeExtensionStoreDialogs();
  for (auto& entry : state->windows) {
    entry.second.explicit_close = true;
    if (entry.second.browser)
      UnloadController::From(entry.second.browser.get())->set_force_skip_warning_user_on_close(true);
  }
  chrome::ExitIgnoreUnloadHandlers();
  FinishIfDrained();
  return BOAZ_HOST_OK;
}
BoazHostResult Shutdown() {
  LOG(INFO) << "Boaz shutdown requested";
  if (auto r = Check(); r != BOAZ_HOST_OK) {
    LOG(INFO) << "Boaz shutdown rejected: result=" << static_cast<int>(r);
    return r;
  }
  if (state->exit_requested) return ForceShutdown();
  LOG(INFO) << "Boaz shutdown accepted";
  state->exit_requested = true;
  if (auto pending = std::exchange(state->blocking_preparation, std::nullopt))
    Notify([&] { pending->completion(pending->context, BOAZ_HOST_CLOSING); });
  CancelNativeOptionalPermissionPrompts();
  CancelNativeExtensionPrompts();
  CancelNativeExtensionStoreDialogs();
  StartShutdownIfReady();
  FinishIfDrained();
  return BOAZ_HOST_OK;
}
#define FORWARD(name, signature, call) \
  BoazHostResult name signature { \
    if (auto r = Check(); r != BOAZ_HOST_OK) return r; \
    return state->tabs->call; \
  }
BoazHostResult CreatePage(BoazHostWindow w, const char* u, BoazHostPage* p) {
  if (p) *p = 0;
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->CreatePage(w, u, p);
}
FORWARD(Navigate, (BoazHostPage p, const char* u), Navigate(p,u))
FORWARD(Back, (BoazHostPage p), GoBack(p))
FORWARD(Forward, (BoazHostPage p), GoForward(p))
FORWARD(Reload, (BoazHostPage p), Reload(p))
FORWARD(ReloadFromOrigin, (BoazHostPage p), ReloadFromOrigin(p))
BoazHostResult SetJavaScriptDisabled(BoazHostPage page, uint8_t disabled) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (disabled > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  return state->tabs->SetJavaScriptDisabled(page, disabled != 0);
}
FORWARD(Activate, (BoazHostPage p, uint8_t f), ActivatePage(p,f != 0))
BoazHostResult NativeView(BoazHostPage p, void** v) {
  if (v) *v = nullptr;
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->GetNativeView(p, v);
}
FORWARD(ClosePage, (BoazHostPage p), ClosePage(p))
#undef FORWARD
// The window's extension toolbar. Normal windows get one when they open: chrome.action.openPopup, commands and
// install feedback need it before Boaz draws any button.
void EnsureExtensionActions(BoazHostWindow id, Window& window) {
  if (window.actions || !window.browser) return;
  const BoazHostWindowOptions options = window.options;
  window.actions = std::make_unique<NativeExtensionActions>(window.browser.get(), base::BindRepeating([](BoazHostWindow id) {
    if (!state || state->exit_requested || !state->windows.contains(id)) return;
    if (state->callbacks.extensions_changed)
      Notify([&] { state->callbacks.extensions_changed(state->callbacks.context, id); });
  }, id), base::BindRepeating([](BoazHostWindowOptions options, const std::string& extension_id, void** view,
                                 gfx::Rect* bounds) {
    *view = nullptr;
    if (!state || state->in_callback || !options.extension_anchor) return false;
    double rect[4] = {0, 0, 0, 0};
    void* found = nullptr;
    const bool ok = Notify([&] { return options.extension_anchor(options.context,
        extension_id.empty() ? nullptr : extension_id.c_str(), &found, rect) != 0; });
    NSView* anchor = (__bridge NSView*)found;
    if (!ok || !anchor || ![anchor isKindOfClass:[NSView class]] ||
        anchor.window != (__bridge NSWindow*)options.native_nswindow || !(rect[2] > 0) || !(rect[3] > 0))
      return false;
    *view = found;
    *bounds = gfx::Rect(static_cast<int>(rect[0]), static_cast<int>(rect[1]),
                        std::max(1, static_cast<int>(rect[2])), std::max(1, static_cast<int>(rect[3])));
    return true;
  }, options), base::BindRepeating([](BoazHostWindowOptions options, void* view, const std::string& title) {
    if (!state || !options.extension_side_panel) return;
    Notify([&] { options.extension_side_panel(options.context, view, title.c_str()); });
  }, options));
  if (window.browser->GetType() == BrowserWindowInterface::TYPE_NORMAL)
    window.global_errors = NativeGlobalErrors::Create(window.browser.get());
}
// The window's actions for its active page, which `page` must be.
NativeExtensionActions* ExtensionActionsFor(BoazHostWindow id, BoazHostPage page, content::WebContents** active,
                                            BoazHostResult* error) {
  auto it = state->windows.find(id);
  if (it == state->windows.end() || !it->second.browser) { *error = BOAZ_HOST_INVALID_HANDLE; return nullptr; }
  auto* browser = it->second.browser.get();
  if (browser->IsDeleteScheduled()) { *error = BOAZ_HOST_CLOSING; return nullptr; }
  auto* tab = browser->GetActiveTabInterface();
  void* view = nullptr;
  if (page) {
    *error = state->tabs->GetNativeView(page, &view);
    if (*error != BOAZ_HOST_OK) return nullptr;
    if (!tab || !view || view != NativeViewForContents(tab->GetContents())) {
      *error = BOAZ_HOST_INVALID_HANDLE;
      return nullptr;
    }
  }
  if (!tab) { *error = BOAZ_HOST_UNAVAILABLE; return nullptr; }
  EnsureExtensionActions(id, it->second);
  *active = tab->GetContents();
  *error = BOAZ_HOST_OK;
  return it->second.actions.get();
}
BoazHostResult ToHost(NativeExtensionActions::Result result) {
  switch (result) {
    case NativeExtensionActions::Result::kOk: return BOAZ_HOST_OK;
    case NativeExtensionActions::Result::kInvalidTarget: return BOAZ_HOST_INVALID_HANDLE;
    case NativeExtensionActions::Result::kInvalidAnchor: return BOAZ_HOST_INVALID_ARGUMENT;
    case NativeExtensionActions::Result::kUnavailable:
    case NativeExtensionActions::Result::kUnsupported: return BOAZ_HOST_UNAVAILABLE;
  }
}
bool ValidExtensionID(const char* id) {
  if (!id) return false;
  const std::string_view value(id);
  return value.size() == 32 && std::ranges::all_of(value, [](char c) { return c >= 'a' && c <= 'p'; });
}
BoazHostResult ExtensionMetadata(BoazHostWindow id, BoazHostPage page,
    const char* extension_id, BoazHostExtensionMetadataVisitor visitor, void* context) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!ValidExtensionID(extension_id) || !visitor || !page) return BOAZ_HOST_INVALID_ARGUMENT;
  content::WebContents* active = nullptr;
  BoazHostResult result;
  auto* actions = ExtensionActionsFor(id, page, &active, &result);
  if (!actions) return result;
  NativeExtensionActions::Metadata metadata;
  if (auto r = ToHost(actions->GetMetadata(active, extension_id, &metadata)); r != BOAZ_HOST_OK) return r;
  Notify([&] { visitor(context, metadata.title.c_str(), metadata.badge_text.c_str(),
      metadata.icon_png.data(), metadata.icon_png.size()); });
  return BOAZ_HOST_OK;
}
BoazHostResult EnumerateExtensions(BoazHostWindow id,
    BoazHostExtensionVisitor visitor, void* context) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!visitor) return BOAZ_HOST_INVALID_ARGUMENT;
  content::WebContents* active = nullptr;
  BoazHostResult result;
  auto* actions = ExtensionActionsFor(id, 0, &active, &result);
  // A window without pages has no toolbar actions to show yet.
  if (!actions) return result == BOAZ_HOST_UNAVAILABLE ? BOAZ_HOST_OK : result;
  std::vector<NativeExtensionActions::Action> list;
  if (auto r = ToHost(actions->GetActions(active, &list)); r != BOAZ_HOST_OK) return r;
  for (const auto& action : list)
    Notify([&] { visitor(context, action.id.c_str(), action.name.c_str(), action.flags); });
  return BOAZ_HOST_OK;
}
BoazHostResult InvokeExtension(BoazHostWindow id, BoazHostPage page,
    const char* extension_id, void* anchor, int32_t x, int32_t y,
    int32_t width, int32_t height) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!ValidExtensionID(extension_id) || !anchor || !page || width <= 0 || height <= 0)
    return BOAZ_HOST_INVALID_ARGUMENT;
  content::WebContents* active = nullptr;
  BoazHostResult result;
  auto* actions = ExtensionActionsFor(id, page, &active, &result);
  if (!actions) return result;
  return ToHost(actions->Invoke(active, extension_id, anchor, gfx::Rect(x, y, width, height)));
}
BoazHostResult ImportStoreExtensionForProfile(BoazHostProfile profile, const char* extension_id, uint8_t enabled,
    BoazHostExtensionImportCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!ValidExtensionID(extension_id) || enabled > 1 || !completion) return BOAZ_HOST_INVALID_ARGUMENT;
  if (state->exit_requested || !state->profiles) return BOAZ_HOST_CLOSING;
  Profile* resolved = state->profiles->Resolve(profile);
  if (!resolved || resolved->IsOffTheRecord()) return BOAZ_HOST_INVALID_HANDLE;
  ++state->pending_extension_imports;
  ImportStoreExtension(resolved, extension_id, enabled != 0, base::BindOnce(
      [](BoazHostExtensionImportCompletion completion, void* context, bool success, std::string error) {
        Notify([&] { completion(context, success ? BOAZ_HOST_OK : BOAZ_HOST_UNAVAILABLE, error.c_str()); });
        CHECK_GT(state->pending_extension_imports, 0u);
        --state->pending_extension_imports;
        FinishIfDrained();
      }, completion, context));
  return BOAZ_HOST_OK;
}
BoazHostResult SetExtensionPinned(BoazHostWindow id, const char* extension_id, uint8_t pinned) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!ValidExtensionID(extension_id) || pinned > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  content::WebContents* active = nullptr;
  BoazHostResult result;
  auto* actions = ExtensionActionsFor(id, 0, &active, &result);
  if (!actions) return result;
  return ToHost(actions->SetPinned(extension_id, pinned != 0));
}
BoazHostResult ShowExtensionMenu(BoazHostWindow id, BoazHostPage page, const char* extension_id,
    void* anchor, int32_t x, int32_t y, int32_t width, int32_t height) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!ValidExtensionID(extension_id) || !anchor || !page || width <= 0 || height <= 0)
    return BOAZ_HOST_INVALID_ARGUMENT;
  content::WebContents* active = nullptr;
  BoazHostResult result;
  auto* actions = ExtensionActionsFor(id, page, &active, &result);
  if (!actions) return result;
  return ToHost(actions->ShowMenu(active, extension_id, anchor, gfx::Rect(x, y, width, height)));
}
BoazHostResult ExtensionAccessRequest(BoazHostWindow id, BoazHostPage page,
    BoazHostExtensionAccessVisitor visitor, void* context) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!visitor || !page) return BOAZ_HOST_INVALID_ARGUMENT;
  content::WebContents* active = nullptr;
  BoazHostResult result;
  auto* actions = ExtensionActionsFor(id, page, &active, &result);
  if (!actions) return result;
  NativeExtensionActions::AccessRequest request;
  if (auto r = ToHost(actions->GetAccessRequest(active, &request)); r != BOAZ_HOST_OK) return r;
  if (request.extension_ids.empty()) return BOAZ_HOST_OK;
  std::vector<const char*> ids;
  for (const auto& extension_id : request.extension_ids) ids.push_back(extension_id.c_str());
  Notify([&] { visitor(context, request.tooltip.c_str(), ids.data(), ids.size()); });
  return BOAZ_HOST_OK;
}
BoazHostResult GrantExtensionAccessRequest(BoazHostWindow id, BoazHostPage page) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!page) return BOAZ_HOST_INVALID_ARGUMENT;
  content::WebContents* active = nullptr;
  BoazHostResult result;
  auto* actions = ExtensionActionsFor(id, page, &active, &result);
  if (!actions) return result;
  return ToHost(actions->GrantAccessRequest(active));
}
BoazHostResult CloseExtensionSidePanel(BoazHostWindow id) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  auto it = state->windows.find(id);
  if (it == state->windows.end() || !it->second.browser) return BOAZ_HOST_INVALID_HANDLE;
  if (it->second.actions) it->second.actions->CloseSidePanel();
  return BOAZ_HOST_OK;
}
BoazHostResult CaptureDocument(BoazHostPage page, BoazHostDocument* document) {
  if (document) *document = 0;
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->CaptureDocument(page, document);
}
BoazHostResult CaptureDocumentOrigin(BoazHostPage page, BoazHostDocument* document,
    char* origin, size_t capacity) {
  if (document) *document = 0;
  if (origin && capacity) origin[0] = '\0';
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->CaptureDocumentOrigin(page, document, origin, capacity);
}
BoazHostResult ReleaseDocument(BoazHostPage page, BoazHostDocument document) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->ReleaseDocument(page, document);
}
BoazHostScriptStatus ScriptStatus(TrustedExecution::Status status) {
  switch (status) {
    case TrustedExecution::Status::kSuccess: return BOAZ_SCRIPT_SUCCESS;
    case TrustedExecution::Status::kInvalidTarget: return BOAZ_SCRIPT_INVALID_TARGET;
    case TrustedExecution::Status::kNavigation: return BOAZ_SCRIPT_NAVIGATION;
    case TrustedExecution::Status::kClosed: return BOAZ_SCRIPT_CLOSED;
    case TrustedExecution::Status::kRendererFailed: return BOAZ_SCRIPT_RENDERER_FAILED;
    case TrustedExecution::Status::kTimeout: return BOAZ_SCRIPT_TIMEOUT;
    case TrustedExecution::Status::kInvalidArgument: return BOAZ_SCRIPT_INVALID_ARGUMENT;
    case TrustedExecution::Status::kBusy: return BOAZ_SCRIPT_BUSY;
  }
}
BoazHostResult ExecuteTrusted(BoazHostPage page, BoazHostDocument document,
    const char* source, size_t source_length, const char* arguments,
    size_t arguments_length, BoazHostScriptCompletion completion, void* context) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  constexpr size_t kLimit = 64 * 1024;
  if (!completion || !source || !arguments || !source_length ||
      source_length > kLimit || arguments_length > kLimit)
    return BOAZ_HOST_INVALID_ARGUMENT;
  std::string_view function(source, source_length);
  if (!base::IsStringUTF8(function)) return BOAZ_HOST_INVALID_ARGUMENT;
  auto dict = base::JSONReader::ReadDict(std::string_view(arguments, arguments_length),
                                       base::JSON_PARSE_RFC, 32);
  if (!dict) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_scripts, std::numeric_limits<uint64_t>::max());
  ++state->pending_scripts;
  auto result = state->tabs->ExecuteTrusted(page, document, base::UTF8ToUTF16(function),
      std::move(*dict), base::BindOnce(
          [](BoazHostPage page, BoazHostDocument document, BoazHostScriptCompletion callback,
             void* context, TrustedExecution::Outcome outcome) {
            CHECK(state);
            auto status = ScriptStatus(outcome.status);
            auto json = outcome.status == TrustedExecution::Status::kSuccess
                ? base::WriteJson(outcome.value) : std::nullopt;
            if (status == BOAZ_SCRIPT_SUCCESS && !json) status = BOAZ_SCRIPT_INVALID_ARGUMENT;
            Notify([&] { callback(context, page, document, status, json ? json->c_str() : nullptr); });
            CHECK_GT(state->pending_scripts, 0u);
            --state->pending_scripts;
            FinishIfDrained();
          }, page, document, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_scripts;
  return result;
}
BoazHostResult WindowLayout(BoazHostWindow window, BoazHostWindowLayout* layout) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->GetWindowLayout(window, layout);
}
BoazHostResult SetSplit(BoazHostWindow window, BoazHostPage first,
    BoazHostPage second, uint8_t vertical, double ratio) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (vertical > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  return state->tabs->SetSplit(window, first, second, vertical != 0, ratio);
}
BoazHostResult SetDevToolsDockPreferences(BoazHostWindow window, int32_t current, int32_t last) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->SetDevToolsDockPreferences(window, current, last);
}
BoazHostResult ClearSplit(BoazHostWindow window) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->ClearSplit(window);
}
BoazHostResult EnumerateSitePermissions(BoazHostPage page, uint64_t navigation,
    BoazHostSitePermissionVisitor visitor, void* context) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->EnumerateSitePermissions(page, navigation, visitor, context);
}
BoazHostResult ResetSitePermission(BoazHostPage page, uint64_t navigation, int32_t kind) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->ResetSitePermission(page, navigation, kind);
}
BoazHostResult SetAutomaticPictureInPictureEnabled(uint8_t enabled) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (enabled > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  state->automatic_picture_in_picture_enabled = enabled != 0;
  return BOAZ_HOST_OK;
}
BoazHostResult SetPageAssistantEnabled(uint8_t enabled) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (enabled > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  state->page_assistant_enabled = enabled != 0;
  return BOAZ_HOST_OK;
}
BoazHostResult SetMenuShortcuts(const BoazHostMenuShortcut* shortcuts, size_t count) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (count && !shortcuts) return BOAZ_HOST_INVALID_ARGUMENT;
  return SetContextMenuShortcuts(shortcuts, count) ? BOAZ_HOST_OK : BOAZ_HOST_INVALID_ARGUMENT;
}
BoazHostResult SetDefaultSearchProvider(const char* name, const char* keyword, const char* url_template) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  if (!name || !*name || !keyword || !*keyword || !url_template || !GURL(url_template).SchemeIsHTTPOrHTTPS() ||
      std::string_view(url_template).find("{searchTerms}") == std::string_view::npos)
    return BOAZ_HOST_INVALID_ARGUMENT;
  state->search_provider = SearchProvider{base::UTF8ToUTF16(name), base::UTF8ToUTF16(keyword), url_template};
  if (auto* manager = g_browser_process->profile_manager())
    for (Profile* profile : manager->GetLoadedProfiles()) ApplySearchProvider(profile);
  return BOAZ_HOST_OK;
}
BoazHostResult TogglePictureInPicture(BoazHostPage page) {
  if (auto r = Check(); r != BOAZ_HOST_OK) return r;
  return state->tabs->TogglePictureInPicture(page);
}
BoazHostResult SetAudioMuted(BoazHostPage page, uint8_t muted) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (muted > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  return state->tabs->SetAudioMuted(page, muted != 0);
}
BoazHostResult IsBusyForResidency(BoazHostPage page, uint8_t* busy) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->IsBusyForResidency(page, busy);
}
BoazHostResult GetZoomFactor(BoazHostPage page, double* factor) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->GetZoomFactor(page, factor);
}
BoazHostResult SetZoomFactor(BoazHostPage page, double factor) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->SetZoomFactor(page, factor);
}
BoazHostResult FindText(BoazHostPage page, const char* text, uint8_t forward) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!text || forward > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  return state->tabs->FindText(page, text, forward != 0);
}
BoazHostResult StopFind(BoazHostPage page) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->StopFind(page);
}
BoazHostResult StopLoading(BoazHostPage page) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->StopLoading(page);
}
BoazHostResult EnumerateHistory(BoazHostPage page, BoazHostHistoryVisitor visitor, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!visitor) return BOAZ_HOST_INVALID_ARGUMENT;
  struct Visit { BoazHostHistoryVisitor visitor; raw_ptr<void> context; } visit{visitor, context};
  return state->tabs->EnumerateHistory(page,
      [](void* opaque, int32_t entry, int32_t offset, const char* url, const char* title) {
        auto* visit = static_cast<Visit*>(opaque);
        Notify([&] { visit->visitor(visit->context, entry, offset, url, title); });
      }, &visit);
}
BoazHostResult GoToHistoryEntry(BoazHostPage page, int32_t entry) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->GoToHistoryEntry(page, entry);
}
BoazHostResult ShowDevTools(BoazHostPage page, BoazHostDevToolsAction action) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->ShowDevTools(page, action);
}
BoazHostResult CaptureFocusedDocumentOrigin(BoazHostPage page, BoazHostDocument* document,
    char* origin, size_t capacity) {
  if (document) *document = 0;
  if (origin && capacity) origin[0] = '\0';
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->CaptureDocumentOrigin(page, document, origin, capacity, true);
}
BoazHostResult CloneDocument(BoazHostPage page, BoazHostDocument document, BoazHostDocument* clone) {
  if (clone) *clone = 0;
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->CloneDocument(page, document, clone);
}
BoazHostResult CaptureVisible(BoazHostPage page, uint64_t request, int32_t width,
    int32_t height, BoazHostCaptureCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!completion) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_captures, std::numeric_limits<uint64_t>::max());
  ++state->pending_captures;
  auto result = state->tabs->CaptureVisible(page, request, width, height,
      base::BindOnce([](BoazHostPage page, uint64_t request,
                       BoazHostCaptureCompletion completion, void* context,
                       VisiblePageCapture::Outcome outcome) {
        CHECK(state);
        Notify([&] { completion(context, page, request, outcome.status,
            outcome.png.empty() ? nullptr : outcome.png.data(), outcome.png.size()); });
        CHECK_GT(state->pending_captures, 0u);
        --state->pending_captures;
        FinishIfDrained();
      }, page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_captures;
  return result;
}
BoazHostResult CaptureFullPage(BoazHostPage page, uint64_t request,
    BoazHostCaptureCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!completion || !request) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_captures, std::numeric_limits<uint64_t>::max());
  ++state->pending_captures;
  auto result = state->tabs->CaptureFullPage(page, request,
      base::BindOnce([](BoazHostPage page, uint64_t request,
                       BoazHostCaptureCompletion completion, void* context,
                       PageEmulation::Result result, std::vector<uint8_t> bytes) {
        CHECK(state);
        BoazHostCaptureStatus status;
        switch (result) {
          case PageEmulation::Result::kSuccess: status = BOAZ_CAPTURE_SUCCESS; break;
          case PageEmulation::Result::kInvalid: status = BOAZ_CAPTURE_INVALID_TARGET; break;
          case PageEmulation::Result::kUnavailable: status = BOAZ_CAPTURE_BUSY; break;
          case PageEmulation::Result::kProtocolError: status = BOAZ_CAPTURE_FAILED; break;
          case PageEmulation::Result::kTimeout: status = BOAZ_CAPTURE_TIMEOUT; break;
          case PageEmulation::Result::kNavigation: status = BOAZ_CAPTURE_NAVIGATION; break;
          case PageEmulation::Result::kClosed: status = BOAZ_CAPTURE_CLOSED; break;
        }
        Notify([&] { completion(context, page, request, status,
            bytes.empty() ? nullptr : bytes.data(), bytes.size()); });
        CHECK_GT(state->pending_captures, 0u);
        --state->pending_captures;
        FinishIfDrained();
      }, page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_captures;
  return result;
}
BoazHostResult CancelFullPage(BoazHostPage page, uint64_t request) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->CancelFullPage(page, request);
}
BoazHostResult CapturePDF(BoazHostPage page, uint64_t request,
    BoazHostCaptureCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!completion) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_captures, std::numeric_limits<uint64_t>::max());
  ++state->pending_captures;
  auto result = state->tabs->CapturePDF(page, request,
      base::BindOnce([](BoazHostPage page, uint64_t request,
                       BoazHostCaptureCompletion completion, void* context, PagePDF::Outcome outcome) {
        CHECK(state);
        BoazHostCaptureStatus status;
        switch (outcome.status) {
          case PagePDF::Status::kSuccess: status = BOAZ_CAPTURE_SUCCESS; break;
          case PagePDF::Status::kInvalid: status = BOAZ_CAPTURE_INVALID_TARGET; break;
          case PagePDF::Status::kNavigation: status = BOAZ_CAPTURE_NAVIGATION; break;
          case PagePDF::Status::kClosed: status = BOAZ_CAPTURE_CLOSED; break;
          case PagePDF::Status::kCrash: status = BOAZ_CAPTURE_RENDERER_FAILED; break;
          case PagePDF::Status::kTimeout: status = BOAZ_CAPTURE_TIMEOUT; break;
          case PagePDF::Status::kBusy: status = BOAZ_CAPTURE_BUSY; break;
          case PagePDF::Status::kTooLarge: status = BOAZ_CAPTURE_TOO_LARGE; break;
          case PagePDF::Status::kFailed: status = BOAZ_CAPTURE_FAILED; break;
          case PagePDF::Status::kCancelled: status = BOAZ_CAPTURE_CANCELLED; break;
        }
        Notify([&] { completion(context, page, request, status,
            outcome.bytes.empty() ? nullptr : outcome.bytes.data(), outcome.bytes.size()); });
        CHECK_GT(state->pending_captures, 0u);
        --state->pending_captures;
        FinishIfDrained();
      }, page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_captures;
  return result;
}
BoazHostResult SetPageFrozen(BoazHostPage page, uint8_t frozen) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (frozen > 1) return BOAZ_HOST_INVALID_ARGUMENT;
  return state->tabs->SetPageFrozen(page, frozen != 0);
}
BoazHostResult SaveMHTML(BoazHostPage page, uint64_t request, const char* absolute_path,
    BoazHostFileCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!completion || !absolute_path) return BOAZ_HOST_INVALID_ARGUMENT;
  const auto path = base::FilePath::FromUTF8Unsafe(absolute_path);
  if (path.AsUTF8Unsafe() != absolute_path) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_captures, std::numeric_limits<uint64_t>::max());
  ++state->pending_captures;
  auto result = state->tabs->SaveMHTML(page, request, path,
      base::BindOnce([](BoazHostPage page, uint64_t request,
                       BoazHostFileCompletion completion, void* context, PageMHTML::Outcome outcome) {
        CHECK(state);
        BoazHostCaptureStatus status;
        switch (outcome.status) {
          case PageMHTML::Status::kSuccess: status = BOAZ_CAPTURE_SUCCESS; break;
          case PageMHTML::Status::kInvalid: status = BOAZ_CAPTURE_INVALID_TARGET; break;
          case PageMHTML::Status::kNavigation: status = BOAZ_CAPTURE_NAVIGATION; break;
          case PageMHTML::Status::kClosed: status = BOAZ_CAPTURE_CLOSED; break;
          case PageMHTML::Status::kCrash: status = BOAZ_CAPTURE_RENDERER_FAILED; break;
          case PageMHTML::Status::kTimeout: status = BOAZ_CAPTURE_TIMEOUT; break;
          case PageMHTML::Status::kFailed: status = BOAZ_CAPTURE_FAILED; break;
        }
        Notify([&] { completion(context, page, request, status, outcome.size); });
        CHECK_GT(state->pending_captures, 0u);
        --state->pending_captures;
        FinishIfDrained();
      }, page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_captures;
  return result;
}
BoazHostResult ReadScrollPosition(BoazHostPage page, uint64_t request,
    BoazHostScrollCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!completion || !request) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_captures, std::numeric_limits<uint64_t>::max());
  ++state->pending_captures;
  auto result = state->tabs->ReadScrollPosition(page,
      base::BindOnce([](BoazHostPage page, uint64_t request, BoazHostScrollCompletion completion,
                       void* context, PageScroll::Result result, double x, double y) {
        CHECK(state);
        BoazHostCaptureStatus status;
        switch (result) {
          case PageScroll::Result::kSuccess: status = BOAZ_CAPTURE_SUCCESS; break;
          case PageScroll::Result::kInvalid: status = BOAZ_CAPTURE_INVALID_TARGET; break;
          case PageScroll::Result::kUnavailable: status = BOAZ_CAPTURE_BUSY; break;
          case PageScroll::Result::kProtocolError: status = BOAZ_CAPTURE_FAILED; break;
          case PageScroll::Result::kTimeout: status = BOAZ_CAPTURE_TIMEOUT; break;
          case PageScroll::Result::kNavigation: status = BOAZ_CAPTURE_NAVIGATION; break;
          case PageScroll::Result::kClosed: status = BOAZ_CAPTURE_CLOSED; break;
        }
        Notify([&] { completion(context, page, request, status, x, y); });
        CHECK_GT(state->pending_captures, 0u);
        --state->pending_captures;
        FinishIfDrained();
      }, page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_captures;
  return result;
}
BoazHostResult CancelPDF(BoazHostPage page, uint64_t request) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->CancelPDF(page, request);
}
BoazHostResult CancelCapture(BoazHostPage page, uint64_t request) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->CancelCapture(page, request);
}
PageEmulation::Completion EmulationCompletion(BoazHostPage page, uint64_t request,
    BoazHostEmulationCompletion completion, void* context) {
  return base::BindOnce(
      [](BoazHostPage page, uint64_t request, BoazHostEmulationCompletion completion,
         void* context, PageEmulation::Result result) {
        CHECK(state);
        BoazHostEmulationStatus status;
        switch (result) {
          case PageEmulation::Result::kSuccess: status = BOAZ_EMULATION_SUCCESS; break;
          case PageEmulation::Result::kInvalid: status = BOAZ_EMULATION_INVALID; break;
          case PageEmulation::Result::kUnavailable: status = BOAZ_EMULATION_UNAVAILABLE; break;
          case PageEmulation::Result::kProtocolError: status = BOAZ_EMULATION_PROTOCOL_ERROR; break;
          case PageEmulation::Result::kTimeout: status = BOAZ_EMULATION_TIMEOUT; break;
          case PageEmulation::Result::kNavigation: status = BOAZ_EMULATION_NAVIGATION; break;
          case PageEmulation::Result::kClosed: status = BOAZ_EMULATION_CLOSED; break;
        }
        Notify([&] { completion(context, page, request, status); });
        CHECK_GT(state->pending_emulations, 0u);
        --state->pending_emulations;
        FinishIfDrained();
      }, page, request, completion, context);
}
BoazHostResult ApplyViewport(BoazHostPage page, const BoazHostViewport* viewport,
    uint64_t request, BoazHostEmulationCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion || (viewport && (viewport->mobile > 1 || viewport->touch > 1 || viewport->landscape > 1)))
    return BOAZ_HOST_INVALID_ARGUMENT;
  std::optional<PageEmulation::Viewport> value;
  if (viewport) value = PageEmulation::Viewport{viewport->width, viewport->height, viewport->dpr,
      viewport->mobile != 0, viewport->touch != 0, viewport->max_touch_points, viewport->landscape != 0};
  CHECK_LT(state->pending_emulations, std::numeric_limits<uint64_t>::max());
  ++state->pending_emulations;
  auto result = state->tabs->ApplyViewport(page, value, EmulationCompletion(page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_emulations;
  return result;
}
BoazHostResult ApplySensors(BoazHostPage page, const BoazHostSensors* sensors,
    uint64_t request, BoazHostEmulationCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion) return BOAZ_HOST_INVALID_ARGUMENT;
  std::optional<PageEmulation::Sensors> value;
  if (sensors) {
    if (sensors->has_location > 1 || sensors->timezone_length > 128 || sensors->locale_length > 128 ||
        (!sensors->timezone && sensors->timezone_length) || (!sensors->locale && sensors->locale_length))
      return BOAZ_HOST_INVALID_ARGUMENT;
    value.emplace();
    if (sensors->has_location) value->location = PageEmulation::Geolocation{
        sensors->latitude, sensors->longitude, sensors->accuracy};
    if (sensors->timezone_length) value->timezone = UNSAFE_BUFFERS(std::string(sensors->timezone, sensors->timezone_length));
    if (sensors->locale_length) value->locale = UNSAFE_BUFFERS(std::string(sensors->locale, sensors->locale_length));
  }
  CHECK_LT(state->pending_emulations, std::numeric_limits<uint64_t>::max());
  ++state->pending_emulations;
  auto result = state->tabs->ApplySensors(page, std::move(value), EmulationCompletion(page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_emulations;
  return result;
}
BoazHostResult ApplyNetwork(BoazHostPage page, const BoazHostNetwork* network,
    uint64_t request, BoazHostEmulationCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion || (network && network->offline > 1)) return BOAZ_HOST_INVALID_ARGUMENT;
  std::optional<PageEmulation::Network> value;
  if (network) value = PageEmulation::Network{network->offline != 0, network->latency_ms,
      network->download_bytes_per_second, network->upload_bytes_per_second};
  CHECK_LT(state->pending_emulations, std::numeric_limits<uint64_t>::max());
  ++state->pending_emulations;
  auto result = state->tabs->ApplyNetwork(page, value, EmulationCompletion(page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_emulations;
  return result;
}
BoazHostResult ApplyCPU(BoazHostPage page, double rate, uint64_t request,
    BoazHostEmulationCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion) return BOAZ_HOST_INVALID_ARGUMENT;
  CHECK_LT(state->pending_emulations, std::numeric_limits<uint64_t>::max());
  ++state->pending_emulations;
  auto result = state->tabs->ApplyCPU(page, rate, EmulationCompletion(page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_emulations;
  return result;
}
BoazHostResult ApplyMedia(BoazHostPage page, const BoazHostMedia* media,
    uint64_t request, BoazHostEmulationCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion) return BOAZ_HOST_INVALID_ARGUMENT;
  std::optional<PageEmulation::Media> value;
  if (media) {
    if (media->type < 0 || media->type > 1 || media->color_scheme < 0 || media->color_scheme > 2 ||
        media->reduced_motion < 0 || media->reduced_motion > 2 || media->contrast < 0 ||
        media->contrast > 2 || media->vision < 0 || media->vision > 6 || media->forced_colors > 1)
      return BOAZ_HOST_INVALID_ARGUMENT;
    value.emplace();
    value->type = static_cast<PageEmulation::Media::MediaType>(media->type);
    value->color_scheme = static_cast<PageEmulation::Media::Preference>(media->color_scheme);
    value->reduced_motion = static_cast<PageEmulation::Media::Preference>(media->reduced_motion);
    value->contrast = static_cast<PageEmulation::Media::Preference>(media->contrast);
    value->vision = static_cast<PageEmulation::Media::Vision>(media->vision);
    value->forced_colors = media->forced_colors != 0;
  }
  CHECK_LT(state->pending_emulations, std::numeric_limits<uint64_t>::max());
  ++state->pending_emulations;
  auto result = state->tabs->ApplyMedia(page, std::move(value), EmulationCompletion(page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_emulations;
  return result;
}
BoazHostResult GetUserAgentDefaults(BoazHostPage page, BoazHostUserAgentVisitor visitor, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!visitor) return BOAZ_HOST_INVALID_ARGUMENT;
  std::optional<PageEmulation::UserAgentDefaults> defaults;
  if (auto result = state->tabs->GetUserAgentDefaults(page, &defaults); result != BOAZ_HOST_OK) return result;
  const auto& value = *defaults;
  base::DictValue metadata;
  metadata.Set("fullVersion", value.full_version);
  metadata.Set("platform", value.platform);
  metadata.Set("platformVersion", value.platform_version);
  metadata.Set("architecture", value.architecture);
  metadata.Set("model", value.model);
  metadata.Set("bitness", value.bitness);
  metadata.Set("mobile", value.mobile);
  metadata.Set("wow64", value.wow64);
  auto brands = [](const std::vector<PageEmulation::BrandVersion>& entries) {
    base::ListValue list;
    for (const auto& entry : entries) {
      base::DictValue item;
      item.Set("brand", entry.brand); item.Set("version", entry.version);
      list.Append(std::move(item));
    }
    return list;
  };
  metadata.Set("brands", brands(value.brands));
  metadata.Set("fullVersionList", brands(value.full_version_list));
  base::ListValue factors;
  for (const auto& factor : value.form_factors) factors.Append(factor);
  metadata.Set("formFactors", std::move(factors));
  std::string json;
  if (!base::JSONWriter::Write(metadata, &json) || json.size() > 65536) return BOAZ_HOST_UNAVAILABLE;
  Notify([&] { visitor(context, value.user_agent.c_str(), value.navigator_platform.c_str(), json.c_str()); });
  return BOAZ_HOST_OK;
}
BoazHostResult ApplyUserAgent(BoazHostPage page, const char* user_agent, size_t length,
    uint64_t request, BoazHostEmulationCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!request || !completion || length > 8192 || (!user_agent && length)) return BOAZ_HOST_INVALID_ARGUMENT;
  std::optional<std::string> value;
  if (user_agent) {
    // Native caller provides length readable bytes; values are copied before returning.
    value = UNSAFE_BUFFERS(std::string(user_agent, length));
    if (!base::IsStringUTF8(*value)) return BOAZ_HOST_INVALID_ARGUMENT;
  }
  CHECK_LT(state->pending_emulations, std::numeric_limits<uint64_t>::max());
  ++state->pending_emulations;
  auto result = state->tabs->ApplyUserAgent(page, std::move(value), EmulationCompletion(page, request, completion, context));
  if (result != BOAZ_HOST_OK) --state->pending_emulations;
  return result;
}
BoazHostResult Print(BoazHostPage page) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  return state->tabs->Print(page);
}
BoazHostResult AutomationStatus(BoazHostAutomationVisitor visitor, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!visitor || !state->automation) return BOAZ_HOST_INVALID_ARGUMENT;
  const auto snapshot = state->automation->Status();
  const auto status = static_cast<BoazHostAutomationState>(snapshot.state);
  Notify([&] { visitor(context, status, state->automation_requested ? 1 : 0,
      snapshot.port, snapshot.error.c_str()); });
  return BOAZ_HOST_OK;
}
BoazHostResult WidevineStatus(BoazHostWidevineState* widevine, char* version, size_t capacity) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (!widevine || !version || capacity < 64) return BOAZ_HOST_INVALID_ARGUMENT;
  std::string installed;
  *widevine = NativeWidevineState(&installed);
  if (installed.size() >= capacity) return BOAZ_HOST_INVALID_ARGUMENT;
  // The C ABI caller supplies `capacity` writable bytes.
  UNSAFE_BUFFERS(memcpy(version, installed.c_str(), installed.size() + 1));
  return BOAZ_HOST_OK;
}
BoazHostResult PrepareBlockingAssets(const char* directory,
    BoazHostBlockingCompletion completion, void* context) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (state->exit_requested) return BOAZ_HOST_CLOSING;
  if (!directory || !completion) return BOAZ_HOST_INVALID_ARGUMENT;
  // The C ABI caller supplies a live, NUL-terminated string for this call.
  const size_t length = UNSAFE_BUFFERS(strnlen(directory, 4097));
  if (!length || length > 4096) return BOAZ_HOST_INVALID_ARGUMENT;
  const base::FilePath path(std::string(directory, length));
  if (!path.IsAbsolute() || path.ReferencesParent()) return BOAZ_HOST_INVALID_ARGUMENT;
  if (state->blocking_preparation || state->blocking_engine) return BOAZ_HOST_UNAVAILABLE;
  const auto id = ++state->blocking_request_id;
  state->blocking_preparation = BlockingPreparation{id, completion, context};
  const bool posted = base::ThreadPool::PostTaskAndReplyWithResult(
      FROM_HERE, {base::MayBlock(), base::TaskPriority::USER_VISIBLE,
                  base::TaskShutdownBehavior::SKIP_ON_SHUTDOWN},
      base::BindOnce(&AdblockEngine::LoadPackaged, path),
      base::BindOnce([](uint64_t id,
          base::expected<std::shared_ptr<const AdblockEngine>, std::string> engine) {
        if (!state || !state->blocking_preparation ||
            state->blocking_preparation->id != id) return;
        auto pending = std::exchange(state->blocking_preparation, std::nullopt);
        BoazHostResult result = BOAZ_HOST_UNAVAILABLE;
        if (state->exit_requested || state->finished) result = BOAZ_HOST_CLOSING;
        else if (engine.has_value()) {
          state->blocking_engine = std::move(*engine);
          result = BOAZ_HOST_OK;
        }
        Notify([&] { pending->completion(pending->context, result); });
      }, id));
  if (!posted) {
    state->blocking_preparation.reset();
    return BOAZ_HOST_UNAVAILABLE;
  }
  return BOAZ_HOST_OK;
}
BoazHostResult ConfigureProfileBlocking(BoazHostProfile profile, uint8_t enabled,
    const char* exception_sites_json) {
  if (auto result = Check(); result != BOAZ_HOST_OK) return result;
  if (state->exit_requested) return BOAZ_HOST_CLOSING;
  if (enabled > 1 || !exception_sites_json) return BOAZ_HOST_INVALID_ARGUMENT;
  // The C ABI caller supplies a live, NUL-terminated string for this call.
  const size_t length = UNSAFE_BUFFERS(strnlen(exception_sites_json, 1024 * 1024 + 1));
  if (length > 1024 * 1024) return BOAZ_HOST_INVALID_ARGUMENT;
  auto sites = base::JSONReader::ReadList(
      std::string_view(exception_sites_json, length), base::JSON_PARSE_RFC);
  if (!sites || sites->size() > 10000) return BOAZ_HOST_INVALID_ARGUMENT;
  auto target = state->profiles ? state->profiles->Blocking(profile) : nullptr;
  if (!target) return BOAZ_HOST_INVALID_HANDLE;
  if (enabled && !state->blocking_engine) return BOAZ_HOST_UNAVAILABLE;
  AdblockProfileState::Config config;
  config.enabled = enabled != 0;
  config.engine = state->blocking_engine;
  for (const auto& site : *sites) {
    if (!site.is_string()) return BOAZ_HOST_INVALID_ARGUMENT;
    config.exception_sites.insert(site.GetString());
  }
  return target->Publish(std::move(config)) ? BOAZ_HOST_OK : BOAZ_HOST_INVALID_ARGUMENT;
}
const BoazHostAPI kAPI = {sizeof(BoazHostAPI), BOAZ_HOST_ABI_VERSION,
  SetCallbacks, CreateWindow, CreatePage, Navigate, Back, Forward, Reload,
  Activate, NativeView, ClosePage, CloseWindow, Shutdown,
  EnumerateExtensions, InvokeExtension, CaptureDocument, ReleaseDocument, ExecuteTrusted,
  WindowLayout, SetSplit, ClearSplit, PrepareProfile, CreateProfileWindow, ReleaseProfile, SetAudioMuted, GetZoomFactor, SetZoomFactor, FindText, StopFind, StopLoading, EnumerateHistory, GoToHistoryEntry, IsBusyForResidency, ShowDevTools, CaptureDocumentOrigin, CaptureVisible, CancelCapture, ApplyViewport, GetUserAgentDefaults, ApplyUserAgent, EnumerateDownloads, DownloadAction, Print, SetExternalTabCount, CapturePDF, CancelPDF, ApplyMedia, ClearCache, ReloadFromOrigin, ApplyNetwork, ApplyCPU, ApplySensors, SetJavaScriptDisabled, AutomationStatus, CaptureFullPage, CancelFullPage, CaptureFocusedDocumentOrigin, CloneDocument, SetDevToolsDockPreferences, ExtensionMetadata, TogglePictureInPicture, EnumerateSitePermissions, ResetSitePermission, SetAutomaticPictureInPictureEnabled, PrepareBlockingAssets, ConfigureProfileBlocking, ImportCookies, WidevineStatus, SetPageAssistantEnabled, SetMenuShortcuts, SetDefaultSearchProvider,
  SetExtensionPinned, ShowExtensionMenu, ExtensionAccessRequest, GrantExtensionAccessRequest, CloseExtensionSidePanel,
  BringWindowForward, SetPageFrozen, SaveMHTML, ReadScrollPosition, ForceShutdown,
  ImportStoreExtensionForProfile};

class MainParts final : public ChromeBrowserMainExtraParts {
 public:
  void PreEarlyInitialization() override {
    CHECK(!state);
    state = new State;
    auto* command = base::CommandLine::ForCurrentProcess();
    CHECK(command->HasSwitch("no-startup-window"));
    CHECK(command->HasSwitch("no-first-run"));
    CHECK_EQ(command->GetSwitchValueASCII("profile-directory"), "Default");
    auto path = command->GetSwitchValuePath("user-data-dir");
    CHECK(path.IsAbsolute());
    CHECK(base::DirectoryExists(path));
    CHECK_EQ(base::MakeAbsoluteFilePath(path), path);
    if (const auto packaged = PackagedApplicationUserDataPath()) {
      base::FilePath resolved;
      CHECK(base::PathService::Get(chrome::DIR_USER_DATA, &resolved));
      CHECK_EQ(path, *packaged);
      CHECK_EQ(resolved, *packaged);
    } else {
      CHECK(base::FilePath(kProfiles).IsParent(path));
    }
    // Canonical spelling rejects symlinks in every existing path component.
    state->profile_path = path.AppendASCII("Default");
    CHECK(!base::IsLink(state->profile_path));
    if (base::PathExists(state->profile_path))
      CHECK_EQ(base::MakeAbsoluteFilePath(state->profile_path), state->profile_path);
  }
  void PostProfileInit(Profile* profile, bool initial) override {
    if (!initial) return;
    CHECK(profile->IsRegularProfile());
    CHECK_EQ(profile->GetPath(), state->profile_path);
    CHECK(!state->profile);
    state->profile = profile;
    state->profile_keep_alive = ScopedProfileKeepAlive::TryAcquire(
        profile, ProfileKeepAliveOrigin::kBrowserWindow);
    CHECK(state->profile_keep_alive);
    state->process_keep_alive = std::make_unique<ScopedKeepAlive>(
        KeepAliveOrigin::APP_CONTROLLER, KeepAliveRestartOption::DISABLED);
  }
  void PostMainMessageLoopRun() override {
    CHECK(state);
    CHECK(state->finished);
    CHECK(state->windows.empty());
    CHECK(!state->blocking_preparation);
    CHECK_EQ(state->pending_scripts, 0u);
    CHECK_EQ(state->pending_captures, 0u);
    CHECK_EQ(state->pending_emulations, 0u);
    CHECK_EQ(state->pending_cache_clears, 0u);
    CHECK_EQ(state->pending_profiles, 0u);
    CHECK(!state->cleanup_pending);
    CHECK(!state->profile);
    CHECK(!state->profile_keep_alive);
    CHECK(!state->process_keep_alive);
    state->tabs.reset();
    delete std::exchange(state, nullptr);
  }
  void PostBrowserStart() override {
    CHECK(state->profile);
    state->tabs = std::make_unique<TabRegistry>();
    state->profiles = std::make_unique<NativeProfiles>(state->profile_path.DirName(), state->profile.get());
    state->automation = std::make_unique<NativeAutomation>(state->profile_path.DirName(),
        g_browser_process->local_state());
    state->automation_requested = base::CommandLine::ForCurrentProcess()->HasSwitch("boaz-automation") ||
        [[NSUserDefaults standardUserDefaults] boolForKey:@"boaz.chromium.automation.enabled"];
    state->automation->Start(state->automation_requested,
        g_browser_process->local_state()->GetBoolean(prefs::kDevToolsRemoteDebuggingAllowed));
    // Checks the installed CDM's signature early, so the first Widevine request can already use Chromium.
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostDelayedTask(FROM_HERE,
        base::BindOnce([] { std::string version; NativeWidevineState(&version); }), base::Seconds(3));
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
        base::BindOnce([] {
          const bool application_ui = base::CommandLine::ForCurrentProcess()->HasSwitch("boaz-app-ui");
          NSString* bundled_ui = [[[NSBundle mainBundle] privateFrameworksPath]
              stringByAppendingPathComponent:@"libBoazApplicationUI.dylib"];
          const base::FilePath library(application_ui ? [bundled_ui fileSystemRepresentation] : kLibrary);
          CHECK_EQ(base::MakeAbsoluteFilePath(library), library);
          void* handle = dlopen(library.value().c_str(), RTLD_NOW | RTLD_LOCAL);
          CHECK(handle) << "Native UI library could not load";
          auto start = reinterpret_cast<BoazNativeUIStart>(dlsym(handle, "BoazNativeUIStart"));
          CHECK(start);
          CHECK_EQ(start(&kAPI), BOAZ_HOST_OK);
        }));
  }
};
}  // namespace

bool RouteNativeReopen() {
  if (!NativeHostEnabled() ||
      !base::CommandLine::ForCurrentProcess()->HasSwitch("boaz-app-ui")) return false;
  pending_native_reopen = true;
  if (state && state->callbacks.reopen_requested) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&DeliverNativeReopen));
  }
  return true;
}
bool RouteExternalURLs(std::vector<std::string> urls) {
  if (!NativeHostEnabled() ||
      !base::CommandLine::ForCurrentProcess()->HasSwitch("boaz-app-ui")) return false;
  if (!urls.empty()) {
    PendingExternalURLs().push_back(std::move(urls));
    // Opening a link from another app is a user action, as typing it in the
    // omnibox is: let the page it loads open an app, e.g. a VPN sign-in's
    // scripted redirect back to its client.
    ExternalProtocolHandler::PermitLaunchUrl();
  }
  if (state && state->callbacks.external_urls) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&DeliverExternalURLs));
  }
  return true;
}
std::shared_ptr<AdblockProfileState> NativeBlockingState(Profile* profile) {
  CHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!state || !state->profiles) return nullptr;
  return state->profiles->Blocking(state->profiles->HandleFor(profile));
}
bool IsNativeExtensionPromptContext(Profile* profile, void* native_window) {
  if (!state || state->exit_requested || state->finished || !state->profiles || !profile ||
      !state->profiles->Owns(profile)) return false;
  for (const auto& [id, window] : state->windows) {
    if (window.browser && !window.browser->IsDeleteScheduled() &&
        window.browser->GetProfile() == profile && window.options.native_nswindow == native_window) return true;
  }
  return false;
}
void NativeExtensionPromptsChanged() {
  if (!state || state->finished) return;
  StartShutdownIfReady();
  FinishIfDrained();
}
void ReportNativePasswordSubmission(content::WebContents* contents,
    std::string origin, std::string username, std::string password) {
  if (!NativeHostEnabled() || !state || state->exit_requested || !state->tabs || !state->profiles ||
      !contents || !state->profiles->Owns(Profile::FromBrowserContext(contents->GetBrowserContext()))) return;
  state->tabs->ReportPasswordSubmission(contents, std::move(origin), std::move(username), std::move(password));
}
void ReportProtectedMediaRequest(content::RenderFrameHost* frame, const std::string& key) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!state || state->exit_requested || !state->tabs || !state->profiles ||
      !state->callbacks.protected_media || !frame) return;
  BoazHostPage page = 0;
  uint64_t navigation = 0;
  auto profile = state->profiles->HandleFor(Profile::FromBrowserContext(frame->GetBrowserContext()));
  if (!profile || !state->tabs->TakeProtectedMediaRequest(frame, &page, &navigation)) return;
  const auto system = key == "com.widevine.alpha" ? BOAZ_KEY_WIDEVINE : BOAZ_KEY_PLAYREADY;
  Notify([&] { state->callbacks.protected_media(state->callbacks.context, page, navigation, profile, system); });
}
bool PageAssistantEnabled(content::WebContents* contents) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  return NativeHostEnabled() && state && !state->exit_requested && state->page_assistant_enabled &&
      state->callbacks.ask_about_page && state->tabs && state->tabs->PageFor(contents);
}
void AskAboutPage(content::WebContents* contents, const std::u16string& selection) {
  if (!PageAssistantEnabled(contents)) return;
  // Posted: the menu is still running its command, and the receiver may call the API in response.
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
      base::BindOnce([](BoazHostPage page, std::string text) {
        if (!state || state->exit_requested || !state->callbacks.ask_about_page) return;
        Notify([&] { state->callbacks.ask_about_page(state->callbacks.context, page, text.c_str()); });
      }, state->tabs->PageFor(contents), base::UTF16ToUTF8(selection)));
}
namespace {
std::optional<BoazHostMenuCommand> MenuCommandFor(int command) {
  switch (command) {
    case IDC_CONTENT_CONTEXT_OPENLINKOFFTHERECORD: return BOAZ_MENU_OPEN_INCOGNITO;
    case IDC_CONTENT_CONTEXT_OPENLINKSPLITVIEW: return BOAZ_MENU_OPEN_SPLIT;
    case IDC_CONTENT_CONTEXT_GENERATE_QR_CODE: return BOAZ_MENU_QR_CODE;
    case kShareCommandId: return BOAZ_MENU_SHARE;
    case kShareImageCommandId: return BOAZ_MENU_SHARE_IMAGE;
    case kSendToDevicesCommandId: return BOAZ_MENU_SEND_TO_DEVICES;
    case kSummarizePageCommandId: return BOAZ_MENU_SUMMARIZE_PAGE;
    default: return std::nullopt;
  }
}
}  // namespace
bool ContextMenuCommandAvailable(content::WebContents* contents, int command) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  const auto menu = MenuCommandFor(command);
  if (!menu || !NativeHostEnabled()) return true;
  if (!state || state->exit_requested || !state->callbacks.menu_command || !state->tabs ||
      !state->tabs->PageFor(contents)) return false;
  uint32_t feature;
  switch (*menu) {
    case BOAZ_MENU_OPEN_SPLIT: feature = BOAZ_MENU_FEATURE_SPLIT; break;
    case BOAZ_MENU_OPEN_INCOGNITO: feature = BOAZ_MENU_FEATURE_INCOGNITO; break;
    case BOAZ_MENU_SEND_TO_DEVICES: feature = BOAZ_MENU_FEATURE_SEND_TO_DEVICES; break;
    default: return true;  // QR codes and Share… work in every window.
  }
  auto* tab = tabs::TabInterface::MaybeGetFromContents(contents);
  auto* browser = tab ? tab->GetBrowserWindowInterface() : nullptr;
  for (const auto& [id, window] : state->windows)
    if (browser && window.browser.get() == browser) return (window.options.menu_features & feature) != 0;
  return false;
}
bool RunContextMenuCommand(content::WebContents* contents, int command, const GURL& url,
    const std::u16string& text) {
  const auto menu = MenuCommandFor(command);
  if (!menu || !NativeHostEnabled()) return false;
  // Never Chromium's: its Incognito window would use an off-the-record profile Boaz doesn't own.
  if (!ContextMenuCommandAvailable(contents, command) || !url.is_valid()) return true;
  // Posted: the menu is still running its command, and the receiver may call the API in response.
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
      base::BindOnce([](BoazHostPage page, BoazHostMenuCommand command, std::string url, std::string text) {
        if (!state || state->exit_requested || !state->callbacks.menu_command) return;
        Notify([&] { state->callbacks.menu_command(state->callbacks.context, page, command, url.c_str(), text.c_str()); });
      }, state->tabs->PageFor(contents), *menu, url.spec(), base::UTF16ToUTF8(text)));
  return true;
}
namespace {
TemplateURLData GoogleLens() {
  return *TemplateURLDataFromPrepopulatedEngine(TemplateURLPrepopulateData::google);
}
}  // namespace
void SearchImageWithGoogleLens(content::WebContents* contents, content::RenderFrameHost* frame,
    const GURL& image_url) {
  auto* helper = contents ? CoreTabHelper::FromWebContents(contents) : nullptr;
  if (!helper || !frame) return;
  // The image itself is posted; a data: or blob: address means nothing to Google.
  helper->SearchWithLens(frame, image_url.SchemeIsHTTPOrHTTPS() ? image_url : GURL(),
      lens::EntryPoint::CHROME_SEARCH_WITH_GOOGLE_LENS_CONTEXT_MENU_ITEM, GoogleLens());
}
void SearchPageWithGoogleLens(content::WebContents* contents) {
  auto* view = contents ? contents->GetRenderWidgetHostView() : nullptr;
  if (!view) return;
  view->CopyFromSurface(gfx::Rect(), gfx::Size(), base::Seconds(4),
      base::BindOnce([](scoped_refptr<base::SingleThreadTaskRunner> runner,
                        base::WeakPtr<content::WebContents> contents, const content::CopyFromSurfaceResult& result) {
        if (!result.has_value() || result->bitmap.drawsNothing()) return;
        // The copy may finish on another thread.
        runner->PostTask(FROM_HERE, base::BindOnce([](base::WeakPtr<content::WebContents> contents, SkBitmap bitmap) {
          auto* helper = contents ? CoreTabHelper::FromWebContents(contents.get()) : nullptr;
          if (!helper) return;
          helper->SearchWithLens(gfx::Image::CreateFrom1xBitmap(bitmap),
              lens::EntryPoint::CHROME_REGION_SEARCH_MENU_ITEM, GoogleLens());
        }, std::move(contents), result->bitmap));
      }, base::SingleThreadTaskRunner::GetCurrentDefault(), contents->GetWeakPtr()));
}
bool ShouldRetainEmptyBrowser(BrowserWindowInterface* browser) {
  if (!NativeHostEnabled() || !state || state->exit_requested || !browser || browser->IsDeleteScheduled()) return false;
  auto* unload = UnloadController::From(browser);
  if (!unload || unload->is_attempting_to_close_browser() || unload->force_skip_warning_user_on_close()) return false;
  for (const auto& [id, window] : state->windows)
    if (window.browser.get() == browser)
      return window.external_tab_count > 0 && !window.explicit_close;
  return false;
}
bool AutomaticPictureInPictureEnabled() {
  CHECK_CURRENTLY_ON(content::BrowserThread::UI);
  return state && !state->exit_requested && state->automatic_picture_in_picture_enabled;
}
bool NativeHostEnabled() {
  return base::CommandLine::ForCurrentProcess()->HasSwitch("boaz-native-host");
}
bool NativeHostCanCreateBrowserWindow(Profile* profile) {
  CHECK_CURRENTLY_ON(content::BrowserThread::UI);
  // Only profiles Boaz opened have a window to show; Chromium's primary profile (and an extension running in it)
  // gets the API's "not allowed" error, as a profile that can't open windows does in Chrome.
  return state && !state->exit_requested && !state->finished && state->profiles && profile &&
      state->profiles->HandleFor(profile) != 0;
}
std::unique_ptr<ChromeBrowserMainExtraParts> CreateNativeHostMainParts() {
  CHECK(NativeHostEnabled());
  return std::make_unique<MainParts>();
}
bool ShouldDisableJavaScript(content::WebContents* contents) {
  return state && state->tabs && state->tabs->IsJavaScriptDisabled(contents);
}
bool IsNativeHostBrowser(BrowserWindowInterface* browser) {
  if (!state) return false;
  for (const auto& [id, window] : state->windows)
    if (window.browser.get() == browser) return true;
  return false;
}
namespace {
BoazHostWindowRole RoleFor(BrowserWindowInterface::Type type) {
  switch (type) {
    case BrowserWindowInterface::TYPE_DEVTOOLS: return BOAZ_WINDOW_DEVTOOLS;
    // Chrome's popup windows: window.open with window features, chrome.windows.create({type: "popup"}).
    case BrowserWindowInterface::TYPE_POPUP:
    case BrowserWindowInterface::TYPE_APP_POPUP: return BOAZ_WINDOW_POPUP;
    default: return BOAZ_WINDOW_BROWSING;
  }
}
}  // namespace
bool FindNativeExtensionAnchor(void* nswindow, const std::vector<std::string>& extension_ids, void** view,
                               gfx::Rect* bounds) {
  CHECK_CURRENTLY_ON(content::BrowserThread::UI);
  if (!state || state->exit_requested || state->in_callback || !nswindow) return false;
  for (auto& [id, window] : state->windows) {
    if (window.options.native_nswindow != nswindow || !window.browser || window.browser->IsDeleteScheduled() ||
        !IsNativeBrowserWindowInFront(window.browser->GetWindow()))
      continue;
    EnsureExtensionActions(id, window);
    return window.actions && window.actions->GetAnchor(extension_ids, view, bounds);
  }
  return false;
}
std::unique_ptr<BrowserWindow, BrowserWindowDeleter>
CreateNativeHostBrowserWindow(BrowserWindowInterface* browser) {
  CHECK_EQ(Check(), BOAZ_HOST_OK);
  CHECK(browser->GetProfile() == state->profile ||
        (state->profiles && state->profiles->Owns(browser->GetProfile())));
  BoazHostWindowOptions options{};
  if (state->pending) {
    options = *state->pending;
    state->pending = nullptr;
  }
  else {
    CHECK(state->callbacks.prepare_window);
    CHECK_EQ(Notify([&] { return state->callbacks.prepare_window(
        state->callbacks.context, state->profiles->HandleFor(browser->GetProfile()),
        RoleFor(browser->GetType()), &options); }), BOAZ_HOST_OK);
  }
  CHECK(ValidOptions(&options));
  auto weak = browser->GetWeakPtr();
  NativeWindowServices services;
  services.request_close = base::BindRepeating([](base::WeakPtr<BrowserWindowInterface> b) {
    if (b) {
      for (auto& [id, window] : state->windows)
        if (window.browser.get() == b.get()) window.explicit_close = true;
      UnloadController::From(b.get())->OnWindowClosing();
    }
  }, weak);
  services.content_view = base::BindRepeating([](BoazHostWindowOptions options) {
    return Notify([&] { return options.content_view(options.context); });
  }, options);
  services.address_field = base::BindRepeating([](BoazHostWindowOptions options) {
    return Notify([&] { return options.address_field(options.context); });
  }, options);
  services.focus_address = base::BindRepeating([](BoazHostWindowOptions options) {
    Notify([&] { options.focus_address(options.context); });
  }, options);
  services.focus_toolbar = base::BindRepeating([](BoazHostWindowOptions options) {
    Notify([&] { options.focus_toolbar(options.context); });
  }, options);
  services.handle_key = base::BindRepeating([](BoazHostWindowOptions options, const input::NativeWebKeyboardEvent& event) {
    if (event.skip_if_unhandled || !event.os_event.Get()) return false;
    return Notify([&] { return options.handle_key(options.context,
        (__bridge void*)event.os_event.Get()) != 0; });
  }, options);
  services.exclusive_access_notice = base::BindRepeating([](BoazHostWindowOptions options, const std::string& text, bool visible) {
    Notify([&] { options.exclusive_access_notice(options.context, text.c_str(), visible); });
  }, options);
  auto window = CreateNativeBrowserWindow(browser, options.native_nswindow, services);
  CHECK(window);
  // Another profile's browser already in this NSWindow stays in front until bring_window_forward.
  for (const auto& [other, entry] : state->windows)
    if (entry.browser && entry.options.native_nswindow == options.native_nswindow)
      SetNativeBrowserWindowInFront(window.get(), false);
  auto id = state->tabs->RegisterWindow(static_cast<Browser*>(browser), options.native_nswindow);
  CHECK(id);
  Window record{weak, options, browser->RegisterBrowserCloseCancelled(base::BindRepeating(
      [](BrowserWindowInterface* browser, BrowserWindowInterface::ClosingStatus status) {
        if (status != BrowserWindowInterface::ClosingStatus::kDeniedByUser &&
            status != BrowserWindowInterface::ClosingStatus::kDeniedByPolicy) return;
        if (state->exit_forced) return;
        state->exit_requested = false;
        state->exit_started = false;
        for (auto& [window_id, entry] : state->windows)
          if (entry.browser.get() == browser) entry.explicit_close = false;
      })), nullptr, {}};
  record.closing = browser->RegisterBrowserDidClose(base::BindRepeating(
      [](BoazHostWindow id, BrowserWindowInterface*) {
        auto it = state->windows.find(id);
        if (it == state->windows.end()) return;
        it->second.global_errors.reset();
        it->second.actions.reset();
      }, id));
  CHECK(state->windows.emplace(id, std::move(record)).second);
  base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(FROM_HERE,
      base::BindOnce([](BoazHostWindow id) {
        auto it = state->windows.find(id);
        if (it == state->windows.end() || !it->second.browser) return;
        EnsureExtensionActions(id, it->second);
        Notify([&] { state->callbacks.window_created(state->callbacks.context,
            id, it->second.options.context); });
      }, id));
  return window;
}
}  // namespace boaz
