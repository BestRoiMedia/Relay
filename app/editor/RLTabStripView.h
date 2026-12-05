#pragma once

#import <Cocoa/Cocoa.h>
#include <relay/documents/document_model.hpp>
#include <relay/documents/project_tree.hpp>
#include <memory>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

@interface RLTabStripView : NSView

@property (nonatomic, copy, nullable) void (^onSelectTab)(uint64_t documentId);
@property (nonatomic, copy, nullable) void (^onCloseTab)(uint64_t documentId);
@property (nonatomic, copy, nullable) void (^onNewTab)(void);

- (void)reloadWithDocuments:(const std::vector<std::shared_ptr<relay::documents::DocumentModel>> &)docs
           activeDocumentId:(uint64_t)activeId;

@end

NS_ASSUME_NONNULL_END
