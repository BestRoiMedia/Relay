#include <tree_sitter/api.h>
extern "C" {
const TSLanguage* tree_sitter_swift(void);
const TSLanguage* tree_sitter_json(void);
}
namespace relay::syntax {
bool syntax_probe_languages() {
    return tree_sitter_swift() != nullptr && tree_sitter_json() != nullptr;
}
}
