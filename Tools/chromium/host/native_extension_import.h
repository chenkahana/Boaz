#ifndef BOAZ_CHROMIUM_NATIVE_EXTENSION_IMPORT_H_
#define BOAZ_CHROMIUM_NATIVE_EXTENSION_IMPORT_H_

#include <string>
#include "base/functional/callback.h"

class Profile;
namespace boaz {
// Downloads and verifies the store CRX. Never loads executable code from Arc's folder.
void ImportStoreExtension(Profile* profile, std::string id, bool enabled,
                          base::OnceCallback<void(bool, std::string)> completion);
}
#endif
