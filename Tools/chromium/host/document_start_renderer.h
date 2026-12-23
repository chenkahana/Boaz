#ifndef BOAZ_DOCUMENT_START_RENDERER_H_
#define BOAZ_DOCUMENT_START_RENDERER_H_
namespace content { class RenderFrame; }
namespace boaz {
void InitializeDocumentStart(content::RenderFrame*);
void RunDocumentStart(content::RenderFrame*);
}
#endif
