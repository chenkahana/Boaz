#include "native_history.h"

#include <utility>

#include "chrome/browser/history/history_service_factory.h"
#include "chrome/browser/profiles/profile.h"
#include "components/history/core/browser/history_types.h"

namespace boaz {
NativeHistory::NativeHistory(Profile* profile, Observer observer) : observer_(std::move(observer)) {
  if (auto* service = HistoryServiceFactory::GetForProfile(profile, ServiceAccessType::EXPLICIT_ACCESS))
    observation_.Observe(service);
}
NativeHistory::~NativeHistory() = default;

void NativeHistory::OnHistoryDeletions(history::HistoryService*, const history::DeletionInfo& info) {
  if (info.is_from_expiration()) return;
  Deletion deletion;
  if (!info.time_range().IsValid()) {
    for (const auto& row : info.deleted_rows()) deletion.urls.push_back(row.url().spec());
  } else {
    // Not `deleted_rows` too: Boaz keeps visits longer than Chromium, and older ones than the range stay.
    deletion.begin = info.time_range().begin();
    deletion.end = info.time_range().end().is_null() ? base::Time::Max() : info.time_range().end();
    if (info.restrict_urls()) {
      deletion.range_restricted = true;
      for (const auto& url : *info.restrict_urls()) deletion.range_urls.push_back(url.spec());
    }
  }
  observer_.Run(std::move(deletion));
}
void NativeHistory::HistoryServiceBeingDeleted(history::HistoryService*) { observation_.Reset(); }
}  // namespace boaz
