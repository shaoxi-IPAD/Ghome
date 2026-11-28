#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""生成 Xcode 工程文件 project.pbxproj（纯文本，避免手写 UUID 出错）"""
import os, hashlib

ROOT = os.path.dirname(os.path.abspath(__file__))
PB = os.path.join(ROOT, "ShaoXiPiano.xcodeproj", "project.pbxproj")

SOURCES = sorted(f for f in os.listdir(os.path.join(ROOT, "ShaoXiPiano", "Sources")) if f.endswith(".swift"))

def uid(key):
    """确定性 UUID：同样的 key 永远得到同样的 24 位十六进制，避免每次重生成都整体漂移"""
    return hashlib.md5(("ghome:" + str(key)).encode()).hexdigest()[:24].upper()

ids = {}
for f in SOURCES + ["ShaoXiPiano.app", "catalog.json"]:
    ids[f] = uid("file:" + f)
for k in ["project", "mainGroup", "srcGroup", "resGroup", "productsGroup",
          "sourcesPhase", "resourcesPhase", "frameworksPhase", "appTarget",
          "projCfgList", "targetCfgList", "debugProj", "releaseProj",
          "debugTarget", "releaseTarget", "xconfig22", "SongResources",
          "Assets", "LaunchScreen"]:
    ids[k] = uid("obj:" + k)

# build files
bf = {}
for f in SOURCES:
    bf[f] = uid("bf:" + f)
bf["catalog.json"] = uid("bf:catalog.json")

L = []
a = L.append
a("// !$*UTF8*$!")
a("{")
a("\tarchiveVersion = 1;")
a("\tclasses = {")
a("\t};")
a("\tobjectVersion = 56;")
a("\tobjects = {")

# PBXBuildFile
a("\n/* Begin PBXBuildFile section */")
for f in SOURCES:
    a(f"\t\t{bf[f]} /* {f} in Sources */ = {{isa = PBXBuildFile; fileRef = {ids[f]} /* {f} */; }};")
songsBF = uid("bf:SongResources")
osmdBF = uid("bf:OSMD")
osmdRef = uid("file:OSMD")
songsRef = ids["SongResources"]
a(f"\t\t{songsBF} /* Songs in Resources */ = {{isa = PBXBuildFile; fileRef = {songsRef} /* Songs */; }};")
a(f"\t\t{osmdBF} /* OSMD in Resources */ = {{isa = PBXBuildFile; fileRef = {osmdRef} /* OSMD */; }};")
assetsBF = uid("bf:Assets")
launchBF = uid("bf:LaunchScreen")
a(f"\t\t{assetsBF} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {ids['Assets']} /* Assets.xcassets */; }};")
a(f"\t\t{launchBF} /* LaunchScreen.storyboard in Resources */ = {{isa = PBXBuildFile; fileRef = {ids['LaunchScreen']} /* LaunchScreen.storyboard */; }};")
a("\t/* End PBXBuildFile section */")

# PBXFileReference
a("\n/* Begin PBXFileReference section */")
for f in SOURCES:
    a(f"\t\t{ids[f]} /* {f} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {f}; sourceTree = \"<group>\"; }};")
a(f"\t\t{osmdRef} /* OSMD */ = {{isa = PBXFileReference; lastKnownFileType = folder; path = OSMD; sourceTree = \"<group>\"; }};")
a(f"\t\t{ids['SongResources']} /* Songs */ = {{isa = PBXFileReference; lastKnownFileType = folder; name = Songs; path = ShaoXiPiano/Resources/Songs; sourceTree = SOURCE_ROOT; }};")
a(f"\t\t{ids['Assets']} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = ShaoXiPiano/Assets.xcassets; sourceTree = SOURCE_ROOT; }};")
a(f"\t\t{ids['LaunchScreen']} /* LaunchScreen.storyboard */ = {{isa = PBXFileReference; lastKnownFileType = file.storyboard; name = LaunchScreen.storyboard; path = ShaoXiPiano/LaunchScreen.storyboard; sourceTree = SOURCE_ROOT; }};")
a(f"\t\t{ids['ShaoXiPiano.app']} /* ShaoXiPiano.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = ShaoXiPiano.app; sourceTree = BUILT_PRODUCTS_DIR; }};")
a("\t/* End PBXFileReference section */")

# PBXFrameworksBuildPhase
a("\n/* Begin PBXFrameworksBuildPhase section */")
a(f"\t\t{ids['frameworksPhase']} /* Frameworks */ = {{")
a("\t\t\tisa = PBXFrameworksBuildPhase;")
a("\t\t\tbuildActionMask = 2147483647;")
a("\t\t\tfiles = (")
a("\t\t\t);")
a("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
a("\t\t};")
a("\t/* End PBXFrameworksBuildPhase section */")

# PBXGroup
a("\n/* Begin PBXGroup section */")
a(f"\t\t{ids['mainGroup']} = {{")
a("\t\t\tisa = PBXGroup;")
a("\t\t\tchildren = (")
a(f"\t\t\t\t{ids['srcGroup']} /* Sources */,")
a(f"\t\t\t\t{ids['resGroup']} /* Resources */,")
a(f"\t\t\t\t{ids['productsGroup']} /* Products */,")
a("\t\t\t);")
a("\t\t\tsourceTree = \"<group>\";")
a("\t\t};")
a(f"\t\t{ids['srcGroup']} /* Sources */ = {{")
a("\t\t\tisa = PBXGroup;")
a("\t\t\tchildren = (")
for f in SOURCES:
    a(f"\t\t\t\t{ids[f]} /* {f} */,")
a("\t\t\t);")
a("\t\t\tpath = ShaoXiPiano/Sources;")
a("\t\t\tsourceTree = SOURCE_ROOT;")
a("\t\t};")
a(f"\t\t{ids['resGroup']} /* Resources */ = {{")
a("\t\t\tisa = PBXGroup;")
a("\t\t\tchildren = (")
a(f"\t\t\t\t{ids['SongResources']} /* Songs */,")
a(f"\t\t\t\t{osmdRef} /* OSMD */,")
a(f"\t\t\t\t{ids['Assets']} /* Assets.xcassets */,")
a(f"\t\t\t\t{ids['LaunchScreen']} /* LaunchScreen.storyboard */,")
a("\t\t\t);")
a("\t\t\tpath = ShaoXiPiano/Resources;")
a("\t\t\tsourceTree = SOURCE_ROOT;")
a("\t\t};")
a(f"\t\t{ids['productsGroup']} /* Products */ = {{")
a("\t\t\tisa = PBXGroup;")
a("\t\t\tchildren = (")
a(f"\t\t\t\t{ids['ShaoXiPiano.app']} /* ShaoXiPiano.app */,")
a("\t\t\t);")
a("\t\t\tname = Products;")
a("\t\t\tsourceTree = \"<group>\";")
a("\t\t};")
a("\t/* End PBXGroup section */")

# PBXNativeTarget
a("\n/* Begin PBXNativeTarget section */")
a(f"\t\t{ids['appTarget']} /* ShaoXiPiano */ = {{")
a("\t\t\tisa = PBXNativeTarget;")
a(f"\t\t\tbuildConfigurationList = {ids['targetCfgList']} /* Build configuration list for PBXNativeTarget \"ShaoXiPiano\" */;")
a("\t\t\tbuildPhases = (")
a(f"\t\t\t\t{ids['sourcesPhase']} /* Sources */,")
a(f"\t\t\t\t{ids['frameworksPhase']} /* Frameworks */,")
a(f"\t\t\t\t{ids['resourcesPhase']} /* Resources */,")
a("\t\t\t);")
a("\t\t\tbuildRules = (")
a("\t\t\t);")
a("\t\t\tdependencies = (")
a("\t\t\t);")
a("\t\t\tname = ShaoXiPiano;")
a("\t\t\tproductName = ShaoXiPiano;")
a(f"\t\t\tproductReference = {ids['ShaoXiPiano.app']} /* ShaoXiPiano.app */;")
a("\t\t\tproductType = \"com.apple.product-type.application\";")
a("\t\t};")
a("\t/* End PBXNativeTarget section */")

# PBXProject
a("\n/* Begin PBXProject section */")
a(f"\t\t{ids['project']} /* Project object */ = {{")
a("\t\t\tisa = PBXProject;")
a("\t\t\tattributes = {")
a("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
a("\t\t\t\tLastUpgradeCheck = 1400;")
a("\t\t\t\tTargetAttributes = {")
a(f"\t\t\t\t\t{ids['appTarget']} = {{")
a("\t\t\t\t\t\tCreatedOnToolsVersion = 14.0;")
a("\t\t\t\t\t};")
a("\t\t\t\t};")
a("\t\t\t};")
a(f"\t\t\tbuildConfigurationList = {ids['projCfgList']} /* Build configuration list for PBXProject \"ShaoXiPiano\" */;")
a("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
a("\t\t\tdevelopmentRegion = en;")
a("\t\t\thasScannedForEncodings = 0;")
a("\t\t\tknownRegions = (")
a("\t\t\t\ten,")
a("\t\t\t\tBase,")
a("\t\t\t);")
a(f"\t\t\tmainGroup = {ids['mainGroup']};")
a("\t\t\tproductRefGroup = " + ids['productsGroup'] + " /* Products */;")
a("\t\t\tprojectDirPath = \"\";")
a("\t\t\tprojectRoot = \"\";")
a("\t\t\ttargets = (")
a(f"\t\t\t\t{ids['appTarget']} /* ShaoXiPiano */,")
a("\t\t\t);")
a("\t\t};")
a("\t/* End PBXProject section */")

# PBXSourcesBuildPhase
a("\n/* Begin PBXSourcesBuildPhase section */")
a(f"\t\t{ids['sourcesPhase']} /* Sources */ = {{")
a("\t\t\tisa = PBXSourcesBuildPhase;")
a("\t\t\tbuildActionMask = 2147483647;")
a("\t\t\tfiles = (")
for f in SOURCES:
    a(f"\t\t\t\t{bf[f]} /* {f} in Sources */,")
a("\t\t\t);")
a("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
a("\t\t};")
a("\t/* End PBXSourcesBuildPhase section */")

# PBXResourcesBuildPhase
a("\n/* Begin PBXResourcesBuildPhase section */")
a(f"\t\t{ids['resourcesPhase']} /* Resources */ = {{")
a("\t\t\tisa = PBXResourcesBuildPhase;")
a("\t\t\tbuildActionMask = 2147483647;")
a("\t\t\tfiles = (")
a(f"\t\t\t\t{osmdBF} /* OSMD in Resources */,")
a(f"\t\t\t\t{songsBF} /* Songs in Resources */,")
a(f"\t\t\t\t{assetsBF} /* Assets.xcassets in Resources */,")
a(f"\t\t\t\t{launchBF} /* LaunchScreen.storyboard in Resources */,")
a("\t\t\t);")
a("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
a("\t\t};")
a("\t/* End PBXResourcesBuildPhase section */")

# XCBuildConfiguration (project)
common_proj = [
    ("ALWAYS_SEARCH_USER_PATHS", "NO"),
    ("CLANG_ENABLE_MODULES", "YES"),
    ("CLANG_ENABLE_OBJC_ARC", "YES"),
    ("COPY_PHASE_STRIP", "NO"),
    ("ENABLE_STRICT_OBJC_MSGSEND", "YES"),
    ("GCC_C_LANGUAGE_STANDARD", "gnu11"),
    ("GCC_NO_COMMON_BLOCKS", "YES"),
    ("GCC_WARN_64_TO_32_BIT_CONVERSION", "YES"),
    ("IPHONEOS_DEPLOYMENT_TARGET", "12.0"),
    ("SDKROOT", "iphoneos"),
]
def cfg_block(cid, name, is_target, extra):
    a(f"\t\t{cid} /* {name} */ = {{")
    a("\t\t\tisa = XCBuildConfiguration;")
    a(f"\t\t\tbuildSettings = {{")
    for k, v in (common_proj if not is_target else []) + extra:
        a(f"\t\t\t\t{k} = {v};")
    a("\t\t\t};")
    a(f"\t\t\tname = {name};")
    a("\t\t};")

a("\n/* Begin XCBuildConfiguration section */")
cfg_block(ids['debugProj'], "Debug", False, [
    ("GCC_OPTIMIZATION_LEVEL", "0"),
    ("GCC_PREPROCESSOR_DEFINITIONS", '("DEBUG=1", "$(inherited)")'),
    ("ONLY_ACTIVE_ARCH", "YES"),
    ("SWIFT_OPTIMIZATION_LEVEL", '"-Onone"'),
])
cfg_block(ids['releaseProj'], "Release", False, [
    ("COPY_PHASE_STRIP", "YES"),
    ("SWIFT_COMPILATION_MODE", "wholemodule"),
    ("SWIFT_OPTIMIZATION_LEVEL", '"-O"'),
    ("VALIDATE_PRODUCT", "YES"),
])
target_common = [
    ("ASSETCATALOG_COMPILER_APPICON_NAME", "AppIcon"),
    ("CODE_SIGN_STYLE", "Automatic"),
    ("CURRENT_PROJECT_VERSION", "2"),
    ("INFOPLIST_FILE", "ShaoXiPiano/Info.plist"),
    ("MARKETING_VERSION", "1.1"),
    ("PRODUCT_BUNDLE_IDENTIFIER", "com.xhnf.shaoxi.piano"),
    # 注意：$(...) 必须加引号，否则旧式 plist 解析器会报 "missing semicolon"
    ("PRODUCT_NAME", '"$(TARGET_NAME)"'),
    ("SWIFT_VERSION", "5.0"),
    ("TARGETED_DEVICE_FAMILY", '"1,2"'),
    ("IPHONEOS_DEPLOYMENT_TARGET", "12.0"),
    ("CODE_SIGNING_ALLOWED", "NO"),
]
cfg_block(ids['debugTarget'], "Debug", True, target_common)
cfg_block(ids['releaseTarget'], "Release", True, target_common + [("COPY_PHASE_STRIP", "YES")])
a("\t/* End XCBuildConfiguration section */")

# XCConfigurationList
a("\n/* Begin XCConfigurationList section */")
for cid, label, cfgs in [
    (ids['projCfgList'], "PBXProject \"ShaoXiPiano\"", [ids['debugProj'], ids['releaseProj']]),
    (ids['targetCfgList'], "PBXNativeTarget \"ShaoXiPiano\"", [ids['debugTarget'], ids['releaseTarget']]),
]:
    a(f"\t\t{cid} /* Build configuration list for {label} */ = {{")
    a("\t\t\tisa = XCConfigurationList;")
    a("\t\t\tbuildConfigurations = (")
    for c in cfgs:
        a(f"\t\t\t\t{c},")
    a("\t\t\t);")
    a("\t\t\tdefaultConfigurationIsVisible = 0;")
    a(f"\t\t\tdefaultConfigurationName = Release;")
    a("\t\t};")
a("\t/* End XCConfigurationList section */")

a("\t};")
a("\trootObject = " + ids['project'] + " /* Project object */;")
a("}")

os.makedirs(os.path.dirname(PB), exist_ok=True)
with open(PB, "w", encoding="utf-8") as f:
    f.write("\n".join(L) + "\n")
print("wrote", PB)
