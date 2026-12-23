#include "document_start_renderer.h"
#include <string>
#include <utility>
#include "base/functional/bind.h"
#include "boaz/document_start.mojom.h"
#include "chrome/common/chrome_isolated_world_ids.h"
#include "content/public/renderer/render_frame.h"
#include "content/public/renderer/render_frame_observer.h"
#include "content/public/renderer/render_frame_observer_tracker.h"
#include "mojo/public/cpp/bindings/associated_receiver.h"
#include "third_party/blink/public/common/associated_interfaces/associated_interface_registry.h"
#include "third_party/blink/public/platform/web_security_origin.h"
#include "third_party/blink/public/platform/web_string.h"
#include "third_party/blink/public/web/web_document.h"
#include "third_party/blink/public/web/web_local_frame.h"
#include "third_party/blink/public/web/web_script_source.h"
#include "url/origin.h"
namespace boaz {
namespace {
class Observer final : public content::RenderFrameObserver,
                       public content::RenderFrameObserverTracker<Observer>,
                       public mojom::DocumentStart {
 public:
  explicit Observer(content::RenderFrame* frame)
      : content::RenderFrameObserver(frame), content::RenderFrameObserverTracker<Observer>(frame) {
    frame->GetAssociatedInterfaceRegistry()->AddInterface<mojom::DocumentStart>(
        base::BindRepeating(&Observer::Bind, base::Unretained(this)));
  }
  ~Observer() override = default;
  void RunAtNextDocumentStart(const url::Origin& origin, const std::string& script) override {
    origin_ = origin;
    script_ = script;
  }
  void Run() {
    const std::string script = std::exchange(script_, {});
    auto* frame = render_frame()->GetWebFrame();
    if (script.empty() || !frame || url::Origin(frame->GetDocument().GetSecurityOrigin()) != origin_) return;
    frame->ExecuteScriptInIsolatedWorld(ISOLATED_WORLD_ID_BOAZ,
        blink::WebScriptSource(blink::WebString::FromUtf8(script)), blink::BackForwardCacheAware::kAllow);
  }
 private:
  void Bind(mojo::PendingAssociatedReceiver<mojom::DocumentStart> receiver) {
    receiver_.reset();
    receiver_.Bind(std::move(receiver));
  }
  void OnDestruct() override { delete this; }
  url::Origin origin_;
  std::string script_;
  mojo::AssociatedReceiver<mojom::DocumentStart> receiver_{this};
};
}
void InitializeDocumentStart(content::RenderFrame* frame) {
  if (frame && frame->IsMainFrame() && !frame->IsInFencedFrameTree() && !Observer::Get(frame)) new Observer(frame);
}
void RunDocumentStart(content::RenderFrame* frame) {
  if (auto* observer = frame ? Observer::Get(frame) : nullptr) observer->Run();
}
}
