#ifndef BOAZ_CHROMIUM_NATIVE_HISTORY_H_
#define BOAZ_CHROMIUM_NATIVE_HISTORY_H_

#include <string>
#include <vector>

#include "base/functional/callback.h"
#include "base/scoped_observation.h"
#include "base/time/time.h"
#include "components/history/core/browser/history_service.h"
#include "components/history/core/browser/history_service_observer.h"

class Profile;

namespace boaz {
// UI-thread only. Reports what a person deletes from a regular profile's history, never what expires by age.
class NativeHistory final : public history::HistoryServiceObserver {
 public:
  struct Deletion {
    // Every visit of these pages.
    std::vector<std::string> urls;
    // Visits in [begin, end), of `range_urls` alone when `range_restricted`. Empty when begin == end.
    base::Time begin, end;
    bool range_restricted = false;
    std::vector<std::string> range_urls;
  };
  using Observer = base::RepeatingCallback<void(Deletion)>;
  NativeHistory(Profile* profile, Observer observer);
  ~NativeHistory() override;

 private:
  void OnHistoryDeletions(history::HistoryService* service, const history::DeletionInfo& info) override;
  void HistoryServiceBeingDeleted(history::HistoryService* service) override;
  const Observer observer_;
  base::ScopedObservation<history::HistoryService, history::HistoryServiceObserver> observation_{this};
};
}  // namespace boaz
#endif
