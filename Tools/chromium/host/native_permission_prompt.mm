#import <AppKit/AppKit.h>
#include "native_permission_prompt.h"
#include "base/check.h"
#include "base/functional/bind.h"
#include "base/logging.h"
#include "base/memory/weak_ptr.h"
#include "base/strings/sys_string_conversions.h"
#include "base/task/single_thread_task_runner.h"
#include "chrome/browser/permissions/system/system_permission_settings.h"
#include "components/permissions/embedded_permission_prompt_flow_model.h"
#include "components/permissions/permission_request.h"
#include "components/permissions/permission_request_data.h"
#include "components/permissions/resolvers/permission_prompt_options.h"
#include "components/permissions/permission_util.h"
#include "components/permissions/request_type.h"
#include "content/public/browser/browser_thread.h"
#include "content/public/browser/web_contents.h"
#include "ui/gfx/native_ui_types.h"
#include "ui/gfx/mac/coordinate_conversion.h"
#include "url/origin.h"

namespace boaz {
namespace {
class NativePermissionPrompt final : public permissions::PermissionPrompt {
 public:
  explicit NativePermissionPrompt(Delegate* delegate)
      : delegate_(delegate->GetWeakPtr()) {
    base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
        FROM_HERE, base::BindOnce(&NativePermissionPrompt::Show,
                                 weak_factory_.GetWeakPtr()));
  }
  ~NativePermissionPrompt() override {
    DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
    weak_factory_.InvalidateWeakPtrs();
    if (alert_.window.sheetParent)
      [alert_.window.sheetParent endSheet:alert_.window
                             returnCode:NSModalResponseAbort];
    [alert_.window orderOut:nil];
  }
  bool UpdateAnchor() override {
    return delegate_ && (!alert_ || alert_.window.sheetParent == Window());
  }
  TabSwitchingBehavior GetTabSwitchingBehavior() override {
    return TabSwitchingBehavior::kDestroyPromptButKeepRequestPending;
  }
  permissions::PermissionPromptDisposition GetPromptDisposition() const override {
    return alert_ ? permissions::PermissionPromptDisposition::CUSTOM_MODAL_DIALOG
                  : permissions::PermissionPromptDisposition::NONE_VISIBLE;
  }
  bool IsAskPrompt() const override { return true; }
  std::optional<gfx::Rect> GetViewBoundsInScreen() const override {
    if (!alert_ || !alert_.window.visible) return std::nullopt;
    return gfx::ScreenRectFromNSRect(alert_.window.frame);
  }
  std::vector<permissions::ElementAnchoredBubbleVariant>
  GetPromptVariants() const override { return {}; }
  std::optional<permissions::feature_params::PermissionElementPromptPosition>
  GetPromptPosition() const override { return std::nullopt; }

 private:
  NSWindow* Window() const {
    auto* contents = delegate_ ? delegate_->GetAssociatedWebContents() : nullptr;
    return contents ? contents->GetTopLevelNativeWindow().GetNativeNSWindow() : nil;
  }
  enum class Decision { kAllow, kOnce, kDeny, kDismiss, kIgnore };
  void Finish(Decision decision) {
    DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
    if (completed_ || !delegate_)
      return;
    completed_ = true;
    auto delegate = delegate_;
    if (accuracy_picker_) {
      prompt_options_ = GeolocationPromptOptions{
          accuracy_picker_.indexOfSelectedItem == 0 ? GeolocationAccuracy::kApproximate
                                                   : GeolocationAccuracy::kPrecise};
    }
    switch (decision) {
      case Decision::kAllow: delegate->Accept(prompt_options_); return;
      case Decision::kOnce: delegate->AcceptThisTime(prompt_options_); return;
      case Decision::kDeny: delegate->Deny(prompt_options_); return;
      case Decision::kDismiss: delegate->Dismiss(prompt_options_); return;
      case Decision::kIgnore: delegate->Ignore(prompt_options_); return;
    }
  }
  void Show() {
    DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
    CHECK([NSThread isMainThread]);
    if (!delegate_ || delegate_->GetCurrentPrompt() != this)
      return;
    NSWindow* window = Window();
    if (!window || window.attachedSheet ||
        delegate_->ShouldCurrentRequestUseQuietUI() ||
        delegate_->ShouldDropCurrentRequestIfCannotShowQuietly()) {
      Finish(Decision::kIgnore);
      return;
    }
    const auto requesting = url::Origin::Create(delegate_->GetRequestingOrigin());
    const auto embedding = url::Origin::Create(delegate_->GetEmbeddingOrigin());
    if (requesting.opaque() || embedding.opaque() || delegate_->Requests().empty()) {
      Finish(Decision::kIgnore);
      return;
    }
    // A page's own permission button (Meet's "Use microphone and camera" is <usermedia>) runs Chromium's
    // step-by-step flow: the site question, then macOS's, then System Settings if macOS says no.
    if (delegate_->Requests().front()->IsEmbeddedPermissionElementInitiated()) {
      using Variant = permissions::EmbeddedPermissionPromptFlowModel::Variant;
      const auto* flow = delegate_->GetEmbeddedPromptFlowModel();
      switch (flow ? flow->prompt_variant() : Variant::kUninitialized) {
        case Variant::kAsk:
        case Variant::kPreviouslyDenied:
        case Variant::kPreviouslyGranted:
          break;
        case Variant::kOsPrompt:
          RequestSystemPermission();
          return;
        case Variant::kOsSystemSettings:
          ShowSystemSettings(window);
          return;
        case Variant::kAdministratorGranted:
        case Variant::kAdministratorDenied:
        case Variant::kUninitialized:
          Finish(Decision::kDismiss);
          return;
      }
    }
    // Chromium CHECKs for a single request; camera and microphone together arrive as two.
    const auto geo_type = delegate_->Requests().size() == 1
        ? delegate_->GetGeolocationPromptType()
        : std::nullopt;
    const bool geolocation = delegate_->Requests().size() == 1 &&
        delegate_->Requests().front()->request_type() == permissions::RequestType::kGeolocation;
    if (geo_type && !geolocation) { Finish(Decision::kIgnore); return; }
    if (geo_type) {
      switch (*geo_type) {
        case permissions::GeolocationPromptType::kApproximateOrPrecise:
          prompt_options_ = GeolocationPromptOptions{delegate_->GetInitialGeolocationAccuracySelection()};
          break;
        case permissions::GeolocationPromptType::kApproximateOnly:
          prompt_options_ = GeolocationPromptOptions{GeolocationAccuracy::kApproximate};
          break;
        case permissions::GeolocationPromptType::kUpgradeToPrecise:
          prompt_options_ = GeolocationPromptOptions{GeolocationAccuracy::kPrecise};
          break;
      }
    }
    NSMutableArray<NSString*>* labels = [NSMutableArray array];
    bool temporary = true;
    for (const auto& request : delegate_->Requests()) {
      const auto type = request->request_type();
      if ((type != permissions::RequestType::kCameraStream &&
           type != permissions::RequestType::kMicStream &&
           type != permissions::RequestType::kNotifications &&
           type != permissions::RequestType::kLocalNetwork &&
           type != permissions::RequestType::kLoopbackNetwork &&
           !(type == permissions::RequestType::kGeolocation && geolocation))) {
        LOG(WARNING) << "Boaz native permission unsupported request type: "
                     << permissions::PermissionKeyForRequestType(type);
        Finish(Decision::kIgnore);
        return;
      }
      [labels addObject:base::SysUTF16ToNSString(request->GetMessageTextFragment())];
      const auto setting = permissions::RequestTypeToContentSettingsType(type);
      temporary &= setting.has_value() &&
          permissions::PermissionUtil::DoesSupportTemporaryGrants(*setting);
    }
    alert_ = [[NSAlert alloc] init];
    alert_.messageText = geolocation ? @"Website location permission" : @"Website permission";
    if (geo_type == permissions::GeolocationPromptType::kApproximateOnly)
      [labels addObject:@"Allow this website to use your approximate location?"];
    if (geo_type == permissions::GeolocationPromptType::kUpgradeToPrecise) {
      alert_.messageText = @"Allow precise location?";
      [labels addObject:@"This website already has approximate location access. Blocking precise location keeps its existing approximate access."];
    }
    if (geo_type == permissions::GeolocationPromptType::kApproximateOrPrecise) {
      NSStackView* accessory = [[NSStackView alloc] initWithFrame:NSMakeRect(0, 0, 300, 34)];
      accessory.orientation = NSUserInterfaceLayoutOrientationHorizontal;
      accessory.spacing = 12;
      [accessory addArrangedSubview:[NSTextField labelWithString:@"Location accuracy"]];
      accuracy_picker_ = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 160, 28) pullsDown:NO];
      [accuracy_picker_ addItemsWithTitles:@[@"Approximate", @"Precise"]];
      [accuracy_picker_ selectItemAtIndex:std::get<GeolocationPromptOptions>(prompt_options_).selected_accuracy == GeolocationAccuracy::kApproximate ? 0 : 1];
      [accuracy_picker_ setAccessibilityLabel:@"Location accuracy"];
      [accessory addArrangedSubview:accuracy_picker_];
      alert_.accessoryView = accessory;
    }
    alert_.informativeText = [NSString stringWithFormat:
        @"Requesting origin: %@\nEmbedding origin: %@\n\n%@",
        base::SysUTF8ToNSString(requesting.Serialize()),
        base::SysUTF8ToNSString(embedding.Serialize()),
        [labels componentsJoinedByString:@"\n"]];
    [alert_ addButtonWithTitle:@"Not Now"];
    [alert_ addButtonWithTitle:geo_type == permissions::GeolocationPromptType::kUpgradeToPrecise ? @"Block Precise Location" : @"Block"];
    [alert_ addButtonWithTitle:@"Allow"];
    if (temporary)
      [alert_ addButtonWithTitle:@"Allow Once"];
    auto weak = weak_factory_.GetWeakPtr();
    [alert_ beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
      if (!weak)
        return;
      Decision decision = Decision::kDismiss;
      if (result == NSAlertSecondButtonReturn) decision = Decision::kDeny;
      if (result == NSAlertThirdButtonReturn) decision = Decision::kAllow;
      if (temporary && result == NSAlertFirstButtonReturn + 3)
        decision = Decision::kOnce;
      weak->Finish(decision);
    }];
  }
  // macOS answers each type separately; the flow moves on once it has answered them all.
  void RequestSystemPermission() {
    std::vector<ContentSettingsType> types;
    for (const auto& request : delegate_->Requests())
      types.push_back(request->GetContentSettingsType());
    pending_system_answers_ = types.size();
    for (const auto type : types) {
      system_permission_settings::Request(
          type, base::BindOnce(&NativePermissionPrompt::SystemPermissionAnswered, weak_factory_.GetWeakPtr()));
    }
  }
  void SystemPermissionAnswered() {
    if (--pending_system_answers_ || !delegate_ || completed_)
      return;
    for (const auto& request : delegate_->Requests()) {
      if (system_permission_settings::CanPrompt(request->GetContentSettingsType()))
        return;  // macOS closed its prompt without deciding.
    }
    completed_ = true;
    delegate_->AdvanceOrFinalizeEmbeddedPromptFlow();
  }
  void ShowSystemSettings(NSWindow* window) {
    ContentSettingsType denied = ContentSettingsType::DEFAULT;
    for (const auto& request : delegate_->Requests()) {
      if (system_permission_settings::IsDenied(request->GetContentSettingsType())) {
        denied = request->GetContentSettingsType();
        break;
      }
    }
    if (denied == ContentSettingsType::DEFAULT) {
      // Turned back on in System Settings since the flow last looked.
      completed_ = true;
      delegate_->AdvanceOrFinalizeEmbeddedPromptFlow();
      return;
    }
    const bool camera = denied == ContentSettingsType::MEDIASTREAM_CAMERA;
    alert_ = [[NSAlert alloc] init];
    alert_.messageText = camera ? @"macOS is blocking Boaz from using your camera"
                                : @"macOS is blocking Boaz from using your microphone";
    alert_.informativeText = @"Turn on Boaz in System Settings, then try again.";
    [alert_ addButtonWithTitle:@"Open System Settings"];
    [alert_ addButtonWithTitle:@"Cancel"];
    auto weak = weak_factory_.GetWeakPtr();
    [alert_ beginSheetModalForWindow:window completionHandler:^(NSModalResponse result) {
      if (!weak || !weak->delegate_)
        return;
      if (result == NSAlertFirstButtonReturn) {
        system_permission_settings::OpenSystemSettings(weak->delegate_->GetAssociatedWebContents(), denied);
      }
      weak->Finish(Decision::kDismiss);
    }];
  }
  base::WeakPtr<Delegate> delegate_;
  size_t pending_system_answers_ = 0;
  NSAlert* __strong alert_ = nil;
  NSPopUpButton* __strong accuracy_picker_ = nil;
  PromptOptions prompt_options_ = std::monostate();
  bool completed_ = false;
  base::WeakPtrFactory<NativePermissionPrompt> weak_factory_{this};
};
}  // namespace
std::unique_ptr<permissions::PermissionPrompt> CreateNativePermissionPrompt(
    content::WebContents* contents, permissions::PermissionPrompt::Delegate* delegate) {
  DCHECK_CURRENTLY_ON(content::BrowserThread::UI);
  CHECK([NSThread isMainThread]);
  CHECK(contents);
  CHECK(delegate);
  CHECK_EQ(contents, delegate->GetAssociatedWebContents());
  return std::make_unique<NativePermissionPrompt>(delegate);
}
}  // namespace boaz
