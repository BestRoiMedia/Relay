#import "RLWindowStateStore.h"
#include <nlohmann/json.hpp>
#include <fstream>
#include <vector>

NSNotificationName const RLRecentItemsDidChangeNotification = @"RLRecentItemsDidChangeNotification";

static constexpr NSUInteger kMaxRecentItems = 10;

@implementation RLWindowStateStore

+ (std::filesystem::path)defaultStateFilePath {
    NSArray<NSURL *> *urls = [[NSFileManager defaultManager] URLsForDirectory:NSApplicationSupportDirectory
                                                                    inDomains:NSUserDomainMask];
    if (urls.count > 0) {
        std::filesystem::path base(urls.firstObject.path.UTF8String);
        return base / "Relay" / "workspace-state.json";
    }
    return std::filesystem::temp_directory_path() / "relay-workspace-state.json";
}

+ (std::filesystem::path)recentItemsFilePath {
    auto p = [self defaultStateFilePath];
    p.replace_filename("recent-items.json");
    return p;
}

+ (void)saveStore:(const relay::documents::DocumentStore &)store
      projectRoot:(const std::optional<std::filesystem::path> &)projectRoot
         viewMode:(relay::core::ViewMode)viewMode
      windowFrame:(NSRect)windowFrame
           toPath:(const std::filesystem::path &)path {
    store.save_workspace_state(path, projectRoot);

    std::filesystem::path uiPath = path;
    uiPath.replace_filename("window-state.json");
    std::error_code ec;
    if (!uiPath.parent_path().empty()) {
        std::filesystem::create_directories(uiPath.parent_path(), ec);
    }
    nlohmann::json j;
    j["view_mode"] = static_cast<int>(viewMode);
    j["x"] = windowFrame.origin.x;
    j["y"] = windowFrame.origin.y;
    j["w"] = windowFrame.size.width;
    j["h"] = windowFrame.size.height;
    std::ofstream out(uiPath, std::ios::trunc);
    if (out) {
        out << j.dump(2);
    }
}

+ (void)loadWindowFrame:(NSRect &)outWindowFrame
               fromPath:(const std::filesystem::path &)path {
    std::filesystem::path uiPath = path;
    uiPath.replace_filename("window-state.json");
    std::ifstream in(uiPath);
    if (!in) return;
    try {
        nlohmann::json j;
        in >> j;
        if (j.contains("x") && j.contains("y") && j.contains("w") && j.contains("h")) {
            CGFloat w = j["w"].get<double>();
            CGFloat h = j["h"].get<double>();
            if (w >= 640.0 && h >= 480.0) {
                outWindowFrame = NSMakeRect(j["x"].get<double>(), j["y"].get<double>(), w, h);
            }
        }
    } catch (...) {
    }
}

+ (BOOL)loadStore:(relay::documents::DocumentStore &)store
      projectRoot:(std::optional<std::filesystem::path> &)outProjectRoot
         viewMode:(relay::core::ViewMode &)outViewMode
      windowFrame:(NSRect &)outWindowFrame
         fromPath:(const std::filesystem::path &)path {
    BOOL ok = store.load_workspace_state(path, outProjectRoot) ? YES : NO;

    std::filesystem::path uiPath = path;
    uiPath.replace_filename("window-state.json");
    std::ifstream in(uiPath);
    if (in) {
        try {
            nlohmann::json j;
            in >> j;
            if (j.contains("view_mode") && j["view_mode"].is_number_integer()) {
                int m = j["view_mode"].get<int>();
                if (m >= 0 && m <= 2) {
                    outViewMode = static_cast<relay::core::ViewMode>(m);
                }
            }
            if (j.contains("x") && j.contains("y") && j.contains("w") && j.contains("h")) {
                CGFloat w = j["w"].get<double>();
                CGFloat h = j["h"].get<double>();
                if (w >= 640.0 && h >= 480.0) {
                    outWindowFrame = NSMakeRect(j["x"].get<double>(), j["y"].get<double>(), w, h);
                }
            }
        } catch (...) {
        }
    }
    return ok;
}

+ (NSArray<NSString *> *)recentPaths {
    auto path = [self recentItemsFilePath];
    std::ifstream in(path);
    if (!in) return @[];

    NSMutableArray<NSString *> *result = [NSMutableArray array];
    try {
        nlohmann::json j;
        in >> j;
        if (j.is_array()) {
            NSFileManager *fm = [NSFileManager defaultManager];
            for (const auto &entry : j) {
                if (!entry.is_string()) continue;
                std::string s = entry.get<std::string>();
                NSString *ns = [NSString stringWithUTF8String:s.c_str()];
                if (ns.length > 0 && [fm fileExistsAtPath:ns] && ![result containsObject:ns]) {
                    [result addObject:ns];
                    if (result.count >= kMaxRecentItems) break;
                }
            }
        }
    } catch (...) {
    }
    return result;
}

+ (void)recordRecentPath:(NSString *)path {
    if (!path || path.length == 0) return;
    NSString *standardized = [path stringByStandardizingPath];
    if (![[NSFileManager defaultManager] fileExistsAtPath:standardized]) return;

    NSMutableArray<NSString *> *items = [[self recentPaths] mutableCopy];
    [items removeObject:standardized];
    [items insertObject:standardized atIndex:0];
    while (items.count > kMaxRecentItems) {
        [items removeLastObject];
    }

    auto filePath = [self recentItemsFilePath];
    std::error_code ec;
    if (!filePath.parent_path().empty()) {
        std::filesystem::create_directories(filePath.parent_path(), ec);
    }

    nlohmann::json j = nlohmann::json::array();
    for (NSString *item in items) {
        j.push_back(item.UTF8String);
    }
    std::ofstream out(filePath, std::ios::trunc);
    if (out) {
        out << j.dump(2);
    }

    [[NSNotificationCenter defaultCenter] postNotificationName:RLRecentItemsDidChangeNotification object:nil];
}

+ (void)clearRecentPaths {
    auto filePath = [self recentItemsFilePath];
    std::error_code ec;
    std::filesystem::remove(filePath, ec);
    [[NSNotificationCenter defaultCenter] postNotificationName:RLRecentItemsDidChangeNotification object:nil];
}

@end
