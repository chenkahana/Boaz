#include "native_extension_import.h"

#include <memory>
#include <utility>
#include "base/functional/bind.h"
#include "base/location.h"
#include "base/task/single_thread_task_runner.h"
#include "chrome/browser/extensions/webstore_standalone_installer.h"
#include "chrome/browser/profiles/profile.h"
#include "content/public/browser/web_contents.h"
#include "extensions/browser/extension_registrar.h"
#include "extensions/browser/extension_registry.h"
#include "extensions/browser/disable_reason.h"

namespace boaz {
namespace {
class ArcExtensionInstaller final : public extensions::WebstoreStandaloneInstaller {
 public:
  ArcExtensionInstaller(Profile* profile, const std::string& id, bool enabled,
                        Callback callback)
      : WebstoreStandaloneInstaller(id, profile, std::move(callback)),
        contents_(content::WebContents::Create(content::WebContents::CreateParams(profile))),
        enabled_(enabled) {}

 private:
  ~ArcExtensionInstaller() override = default;
  bool CheckRequestorAlive() const override { return !profile()->ShutdownStarted(); }
  bool ShouldShowPostInstallUI() const override { return false; }
  content::WebContents* GetWebContents() const override { return contents_.get(); }
  // Import from Arc explicitly opts into reinstalling the selected profile's store extensions.
  std::unique_ptr<extensions::InstallPromptData> CreateInstallPrompt() const override {
    return nullptr;
  }
  void CompleteInstall(extensions::webstore_install::Result result,
                       const std::string& error) override {
    if (result == extensions::webstore_install::SUCCESS && !enabled_)
      extensions::ExtensionRegistrar::Get(profile())->DisableExtension(
          id(), {extensions::disable_reason::DISABLE_USER_ACTION});
    WebstoreStandaloneInstaller::CompleteInstall(result, error);
  }
  std::unique_ptr<content::WebContents> contents_;
  const bool enabled_;
};
}

void ImportStoreExtension(Profile* profile, std::string id, bool enabled,
                          base::OnceCallback<void(bool, std::string)> completion) {
  // Always complete asynchronously, including an id already installed in this profile.
  auto done = base::BindOnce(
      [](base::OnceCallback<void(bool, std::string)> callback, bool success,
         const std::string& error, extensions::webstore_install::Result) {
        base::SingleThreadTaskRunner::GetCurrentDefault()->PostTask(
            FROM_HERE, base::BindOnce(std::move(callback), success, error));
      }, std::move(completion));
  if (extensions::ExtensionRegistry::Get(profile)->GetInstalledExtension(id)) {
    std::move(done).Run(true, "", extensions::webstore_install::SUCCESS);
    return;
  }
  // BeginInstall keeps itself alive until completion or profile shutdown.
  (new ArcExtensionInstaller(profile, id, enabled, std::move(done)))->BeginInstall();
}
}
