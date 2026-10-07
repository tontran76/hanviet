//
//  hanviet-Bridging-Header.h
//  hanviet
//
//  Deliverable 1 — Swift <-> Objective-C(++) bridging header.
//
//  Xcode configuration (already applied in project.pbxproj for Debug and
//  Release of the "hanviet" target):
//
//      SWIFT_OBJC_BRIDGING_HEADER = hanviet/hanviet-Bridging-Header.h
//
//  Rules:
//   * Only plain Objective-C headers may be imported here (no C++ / no STL):
//     Swift cannot parse C++ declarations, so all C++ types (HandwrittenEngine,
//     ncnn::Net, std::vector) stay hidden inside HandwrittenEngineWrapper.mm.
//   * Paths are relative to this file's directory (hanviet/).
//   * The wrapper is compiled as Objective-C++ (.mm) by the target's Sources
//     build phase — the folder "hanviet" is a PBXFileSystemSynchronizedRootGroup,
//     so any .mm/.cpp/.c/.swift added under hanviet/ is compiled automatically.
//

#ifndef hanviet_Bridging_Header_h
#define hanviet_Bridging_Header_h

// Layer 2 facade: HandwrittenEngineWrapper, PredictionResult,
// PredictionCandidate (all NSObject subclasses -> imported into Swift as
// normal classes: init(paramPath:binPath:charsetPath:),
// recognizeCharacter(from:), result.candidates, result.latencyMs, ...).
#import "Native/HandwrittenEngineWrapper.h"

#endif /* hanviet_Bridging_Header_h */
