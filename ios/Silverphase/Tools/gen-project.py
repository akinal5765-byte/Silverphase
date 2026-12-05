#!/usr/bin/env python3
"""Generate the iOS project; all shared references stay relative to the repo."""
from pathlib import Path
import hashlib
import os
import plistlib
import sys
root = Path(__file__).resolve().parents[1]
repo = root.parents[1]
damage_lab = '--film-damage-lab' in sys.argv
project_name = 'SilverphaseFilmDamageLab.xcodeproj' if damage_lab else 'Silverphase.xcodeproj'
bundle_prefix = 'com.silverphase.editor.filmdamagelab' if damage_lab else 'com.silverphase.editor'
shared = repo / 'modern_UI/Spektrafilm/Spektrafilm/Model'
sources = sorted((root / 'Sources').glob('*.swift')) + [root / 'Sources/SilverphaseFTPReceiver.mm'] + [shared / 'StockCatalogCore.swift', shared / 'ParamValue.swift', shared / 'Geometry.swift', shared / 'CameraBrightnessFit.swift', shared / 'OutputGamutPolicy.swift', shared / 'RAWDecodeSharpening.swift', shared.parent / 'Canvas/FilmDamage.swift']
def uid(value): return hashlib.sha1(value.encode()).hexdigest()[:24].upper()
def quote(value): return '"' + value.replace('\\', '\\\\').replace('"', '\\"').replace('\n', '\\n') + '"'
objects = []
def obj(key, body):
    ident = uid(key); objects.append(f'{ident} = {{ {body} }};'); return ident
refs, builds = [], []
for source in sources:
    path = os.path.relpath(source, root)
    file_type = 'sourcecode.cpp.objcpp' if source.suffix == '.mm' else 'sourcecode.swift'
    ref = obj(path, f'isa = PBXFileReference; lastKnownFileType = {file_type}; path = {quote(path)}; sourceTree = SOURCE_ROOT;')
    refs.append(ref)
    builds.append(obj('build:' + path, f'isa = PBXBuildFile; fileRef = {ref};'))
# Both platforms compile the same Icon Composer source; no copied PNG catalog.
icon_path = os.path.relpath(repo / 'modern_UI/Spektrafilm/Spektrafilm/Silverphase.icon', root)
icon_ref = obj('app-icon', f'isa = PBXFileReference; lastKnownFileType = folder.iconcomposer.icon; path = {quote(icon_path)}; sourceTree = SOURCE_ROOT;')
refs.append(icon_ref)
icon_build = obj('build:app-icon', f'isa = PBXBuildFile; fileRef = {icon_ref};')
privacy_ref = obj('privacy-manifest', 'isa = PBXFileReference; lastKnownFileType = text.xml; path = PrivacyInfo.xcprivacy; sourceTree = SOURCE_ROOT;')
refs.append(privacy_ref)
privacy_build = obj('build:privacy-manifest', f'isa = PBXBuildFile; fileRef = {privacy_ref};')
related_icon_path = os.path.relpath(repo / 'screenshots/related-apps/layerlight-icon.png', root)
related_icon_ref = obj('layerlight-icon', f'isa = PBXFileReference; lastKnownFileType = image.png; path = {quote(related_icon_path)}; sourceTree = SOURCE_ROOT;')
refs.append(related_icon_ref)
related_icon_build = obj('build:layerlight-icon', f'isa = PBXBuildFile; fileRef = {related_icon_ref};')
# Localized OS-owned text: permission prompts, widgets and App Intents.
existing_locales = ('en', 'zh-Hans', 'zh-Hant')
catalog_locales = tuple(locale for locale in ('ja', 'ko', 'de', 'fr', 'es')
                        if (root / f'Resources/MobileCopy/{locale}.lproj/MobileCopy.json').is_file())
locales = existing_locales + catalog_locales
def localized_group(directory, filename, languages=locales, file_type='text.plist.strings'):
    children = []
    for locale in languages:
        path = f'Resources/{directory}/{locale}.lproj/{filename}'
        if not (root / path).is_file():
            sys.exit(f'Missing localized resource: {path}')
        children.append(obj(path, f'isa = PBXFileReference; lastKnownFileType = {file_type}; name = {quote(locale)}; path = {quote(path)}; sourceTree = SOURCE_ROOT;'))
    group_ref = obj(directory + ':' + filename, f'isa = PBXVariantGroup; children = ({",".join(children)}); name = {quote(filename)}; sourceTree = "<group>";')
    refs.append(group_ref)
    return group_ref

def resource_build(target, group_ref):
    return obj(target + ':resource:' + group_ref, f'isa = PBXBuildFile; fileRef = {group_ref};')

app_permissions = localized_group('System', 'InfoPlist.strings')
locked_permissions = localized_group('LockedCamera', 'InfoPlist.strings')
system_actions = localized_group('System', 'Localizable.strings')
copy_groups = ((localized_group('MobileCopy', 'MobileCopy.json', catalog_locales, 'text.json'),)
               if catalog_locales else ())
app_shortcuts = obj('app-shortcuts-catalog', 'isa = PBXFileReference; lastKnownFileType = text.json.xcstrings; path = "Resources/AppShortcuts.xcstrings"; sourceTree = SOURCE_ROOT;')
refs.append(app_shortcuts)
app_localized_builds = ','.join(resource_build('app', ref)
                                for ref in (app_permissions, system_actions, app_shortcuts) + copy_groups)
resource_phase = obj('resources', f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({icon_build},{privacy_build},{related_icon_build},{app_localized_builds}); runOnlyForDeploymentPostprocessing = 0;')
product = obj('product', 'isa = PBXFileReference; explicitFileType = wrapper.application; path = Silverphase.app; sourceTree = BUILT_PRODUCTS_DIR;')
source_phase = obj('sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(builds)}); runOnlyForDeploymentPostprocessing = 0;')
script_phase = obj('engine', 'isa = PBXShellScriptBuildPhase; buildActionMask = 2147483647; alwaysOutOfDate = 1; files = (); inputPaths = (); outputPaths = (); runOnlyForDeploymentPostprocessing = 0; shellPath = /bin/bash; shellScript = "bash \\\"$SRCROOT/Tools/build-engine.sh\\\"";')
app_info = plistlib.loads((root / 'Info.plist').read_bytes())
debug_info = plistlib.dumps({**app_info,
    'NSCameraUsageDescription': '拍摄照片或在联机拍摄时接收外接相机原片，以所选胶片显影。',
    'NSLocalNetworkUsageDescription': 'Silverphase browses and imports original photos from your camera on your local network.',
    'NSBonjourServices': ['_ftp._tcp.'],
    'NSBluetoothAlwaysUsageDescription': 'Connect to a Sony camera you choose to import photos.',
    'NSAccessorySetupKitSupports': ['Bluetooth'],
    'SilverphaseCameraLabMode': '$(SILVERPHASE_CAMERA_LAB_FLAGS)',
    'NSAccessorySetupBluetoothCompanyIdentifiers': ['012D'],
    'NSAccessorySetupBluetoothServices': ['8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF'],
}, sort_keys=False)
# Explicit opt-in for an unsigned internal archive, not an App Store submission.
# It keeps the official identities but grants no signing capabilities by itself.
camera_candidate_info = plistlib.dumps({**app_info,
    'NSLocalNetworkUsageDescription': 'Silverphase browses and imports original photos from your camera on your local network.',
    'NSBluetoothAlwaysUsageDescription': 'Connect to a Sony camera you choose to import photos.',
    'NSAccessorySetupKitSupports': ['Bluetooth'],
    'NSAccessorySetupBluetoothCompanyIdentifiers': ['012D'],
    'NSAccessorySetupBluetoothServices': ['8000CC00-CC00-FFFF-FFFF-FFFFFFFFFFFF'],
    'SilverphaseCameraReleaseCandidate': True,
    'BGTaskSchedulerPermittedIdentifiers': ['$(PRODUCT_BUNDLE_IDENTIFIER).cameraImport.*'],
    'UIBackgroundModes': ['processing'],
}, sort_keys=False)
for name, contents in [('Debug-Info.plist', debug_info), ('CameraCandidate-Info.plist', camera_candidate_info)]:
    path = root / name
    if '--check' in sys.argv:
        if not path.exists() or path.read_bytes() != contents:
            sys.exit(f'{name} is stale; run Tools/gen-project.py')
    else:
        path.write_bytes(contents)
configs = []
for name in ['Debug', 'Release']:
    settings = {
        'PRODUCT_NAME': 'Silverphase', 'PRODUCT_BUNDLE_IDENTIFIER': bundle_prefix,
        'MARKETING_VERSION': app_info['CFBundleShortVersionString'], 'CURRENT_PROJECT_VERSION': app_info['CFBundleVersion'],
        'ASSETCATALOG_COMPILER_APPICON_NAME': 'Silverphase',
        'SDKROOT': 'iphoneos', 'SUPPORTED_PLATFORMS': 'iphoneos iphonesimulator', 'IPHONEOS_DEPLOYMENT_TARGET': '18.0',
        'TARGETED_DEVICE_FAMILY': '1,2', 'ARCHS': 'arm64', 'SWIFT_VERSION': '6.0',
        'SWIFT_STRICT_CONCURRENCY': 'complete', 'SWIFT_OBJC_BRIDGING_HEADER': '$(SRCROOT)/Sources/EngineBridge.h',
        'HEADER_SEARCH_PATHS': '$(SRCROOT)/../../engine/include', 'INFOPLIST_FILE': 'Info.plist',
        'CODE_SIGN_STYLE': 'Automatic', 'CODE_SIGN_ENTITLEMENTS': 'Silverphase.entitlements', 'ENABLE_USER_SCRIPT_SANDBOXING': 'NO',
        'OTHER_LDFLAGS': '$(DERIVED_FILE_DIR)/libSilverphaseEngine.a -lc++ -framework Metal -framework Foundation -framework QuartzCore -framework Accelerate -framework CoreText -framework CoreGraphics',
        'CLANG_MODULE_CACHE_PATH': '$(DERIVED_FILE_DIR)/module-cache',
        'SWIFT_OPTIMIZATION_LEVEL': '-Onone' if name == 'Debug' else '-O',
        'ALWAYS_SEARCH_USER_PATHS': 'NO', 'SWIFT_ACTIVE_COMPILATION_CONDITIONS': ('SILVERPHASE_APP DEBUG $(SILVERPHASE_CAMERA_LAB_FLAGS) $(SILVERPHASE_CAMERA_LAB_DAMAGE_FLAGS)' + (' SILVERPHASE_FILM_DAMAGE_LAB' if damage_lab else '')) if name == 'Debug' else 'SILVERPHASE_APP SILVERPHASE_FILM_DAMAGE_LAB $(SILVERPHASE_CAMERA_CANDIDATE_FLAGS)',
        'DEBUG_INFORMATION_FORMAT': 'dwarf' if name == 'Debug' else 'dwarf-with-dsym', 'GENERATE_INFOPLIST_FILE': 'NO',
    }
    settings['CLANG_ENABLE_OBJC_ARC'] = 'YES'
    settings['CLANG_CXX_LANGUAGE_STANDARD'] = 'c++20'
    if name == 'Debug':
        settings['GCC_PREPROCESSOR_DEFINITIONS'] = '$(inherited) DEBUG=1'
        settings['INFOPLIST_FILE'] = 'Debug-Info.plist'
    else:
        # Host-only variables: the same xcodebuild invocation must not
        # overwrite the Info.plists or compile flags for either extension.
        settings['SILVERPHASE_APP_RELEASE_INFO'] = 'Info.plist'
        settings['INFOPLIST_FILE'] = '$(SILVERPHASE_APP_RELEASE_INFO)'
    configs.append(obj('config:' + name, 'isa = XCBuildConfiguration; name = ' + name + '; buildSettings = {' + ''.join(k + ' = ' + quote(v) + ';' for k,v in settings.items()) + '};'))
config_list = obj('configs', f'isa = XCConfigurationList; buildConfigurations = ({",".join(configs)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
extension_targets, extension_dependencies, extension_phases = [], [], []
for name, suffix, extra_sources, extensionkit in [
    ('CameraControl', 'camera-control', [], False),
    ('LockedCamera', 'locked-camera', ['MobileCameraCanvas', 'MobileCameraCapturePose', 'MobileCaptureLocation', 'MobileCamera', 'MobileCameraCapture', 'MobileCameraChrome', 'MobileDevelopment', 'MobileFailure', 'EditorDesign'], True),
]:
    entry = f'CameraExtensions/{name}.swift'
    ref = obj(entry, f'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = {quote(entry)}; sourceTree = SOURCE_ROOT;')
    refs.append(ref)
    extension_builds = [obj('build:' + entry, f'isa = PBXBuildFile; fileRef = {ref};')]
    # `MobileLocalization` and `MobileStrings` ride along with every target that
    # compiles `MobileCameraRecipe`: that enum's `title` is copy, and the
    # lock-screen camera draws it. The extension carries its own copy of the
    # three-column lookup rather than importing the app's — an app extension
    # cannot see the host's symbols, and the table is a few kilobytes.
    for source in ['SilverphaseCameraCaptureIntent', 'MobileCameraRecipe',
                   'MobileLocalization', 'MobileStrings'] + extra_sources:
        ref = uid(f'Sources/{source}.swift')
        extension_builds.append(obj(f'{name}:build:{source}', f'isa = PBXBuildFile; fileRef = {ref};'))
    localized_groups = ((system_actions, locked_permissions) if extensionkit else (system_actions,)) + copy_groups
    localized_builds = ','.join(resource_build(name, ref) for ref in localized_groups)
    extension_resource_phases = [obj(name + ':resources', f'isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = ({localized_builds}); runOnlyForDeploymentPostprocessing = 0;')]
    if extensionkit:
        catalog_source = os.path.relpath(shared / 'StockCatalogCore.swift', root)
        extension_builds.append(obj(f'{name}:build:StockCatalogCore', f'isa = PBXBuildFile; fileRef = {uid(catalog_source)};'))
        catalog_path = os.path.relpath(shared.parent / 'Resources/StockCatalog.json', root)
        catalog_ref = obj(name + ':catalog-ref', f'isa = PBXFileReference; lastKnownFileType = text.json; path = {quote(catalog_path)}; sourceTree = SOURCE_ROOT;')
        refs.append(catalog_ref)
        catalog_build = obj(name + ':catalog-build', f'isa = PBXBuildFile; fileRef = {catalog_ref};')
        extension_resource_phases.append(obj(name + ':catalog-copy', f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = AppResources; dstSubfolderSpec = 7; files = ({catalog_build}); runOnlyForDeploymentPostprocessing = 0;'))
        for shader in [root / 'Shaders/MobileView.metal', repo / 'modern_UI/Spektrafilm/Spektrafilm/Canvas/Shaders.metal']:
            path = os.path.relpath(shader, root)
            ref = obj(path, f'isa = PBXFileReference; lastKnownFileType = sourcecode.metal; path = {quote(path)}; sourceTree = SOURCE_ROOT;')
            refs.append(ref)
            extension_builds.append(obj(f'{name}:build:{path}', f'isa = PBXBuildFile; fileRef = {ref};'))
    phase = obj(name + ':sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({",".join(extension_builds)}); runOnlyForDeploymentPostprocessing = 0;')
    extension_type = 'extensionkit-extension' if extensionkit else 'app-extension'
    file_type = 'wrapper.extensionkit-extension' if extensionkit else 'wrapper.app-extension'
    extension_product = obj(name + ':product', f'isa = PBXFileReference; explicitFileType = {file_type}; path = {name}.appex; sourceTree = BUILT_PRODUCTS_DIR;')
    refs.append(extension_product)
    settings = {
        'PRODUCT_NAME': name, 'PRODUCT_BUNDLE_IDENTIFIER': bundle_prefix + '.' + suffix,
        'SDKROOT': 'iphoneos', 'SUPPORTED_PLATFORMS': 'iphoneos iphonesimulator',
        'IPHONEOS_DEPLOYMENT_TARGET': '18.0', 'TARGETED_DEVICE_FAMILY': '1,2', 'ARCHS': 'arm64',
        'SWIFT_VERSION': '6.0', 'CODE_SIGN_STYLE': 'Automatic', 'SKIP_INSTALL': 'YES',
        'APPLICATION_EXTENSION_API_ONLY': 'YES', 'GENERATE_INFOPLIST_FILE': 'YES', 'ALWAYS_SEARCH_USER_PATHS': 'NO',
        'INFOPLIST_FILE': f'CameraExtensions/{name}-Info.plist',
        'INFOPLIST_KEY_CFBundleDisplayName': 'Silverphase',
        'MARKETING_VERSION': app_info['CFBundleShortVersionString'], 'CURRENT_PROJECT_VERSION': app_info['CFBundleVersion'],
        'LD_RUNPATH_SEARCH_PATHS': '$(inherited) @executable_path/Frameworks @executable_path/../../Frameworks',
    }
    if extensionkit:
        settings['INFOPLIST_KEY_NSCameraUsageDescription'] = app_info['NSCameraUsageDescription']
        settings['MTL_COMPILER_FLAGS'] = '-DSILVERPHASE_LOCKED_CAMERA -fmetal-math-mode=safe -fmetal-math-fp32-functions=precise'
    extension_configs = [obj(f'{name}:config:{configuration}', f'isa = XCBuildConfiguration; name = {configuration}; buildSettings = {{' +
                             ''.join(k + ' = ' + quote(v) + ';' for k, v in settings.items()) + '};')
                         for configuration in ['Debug', 'Release']]
    extension_config_list = obj(name + ':configs', f'isa = XCConfigurationList; buildConfigurations = ({",".join(extension_configs)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
    extension_target = obj(name + ':target', f'isa = PBXNativeTarget; name = {name}; productName = {name}; productReference = {extension_product}; productType = "com.apple.product-type.{extension_type}"; buildConfigurationList = {extension_config_list}; buildPhases = ({",".join([phase] + extension_resource_phases)}); buildRules = (); dependencies = ();')
    extension_targets.append(extension_target)
    proxy = obj(name + ':proxy', f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {extension_target}; remoteInfo = {name};')
    extension_dependencies.append(obj(name + ':dependency', f'isa = PBXTargetDependency; target = {extension_target}; targetProxy = {proxy};'))
    embedded = obj(name + ':embedded', f'isa = PBXBuildFile; fileRef = {extension_product}; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy,);}};')
    destination, path = (16, '$(EXTENSIONS_FOLDER_PATH)') if extensionkit else (13, '')
    extension_phases.append(obj(name + ':embed', f'isa = PBXCopyFilesBuildPhase; buildActionMask = 2147483647; dstPath = {quote(path)}; dstSubfolderSpec = {destination}; files = ({embedded}); runOnlyForDeploymentPostprocessing = 0;'))
group = obj('group', f'isa = PBXGroup; children = ({",".join(refs + [product, uid("uitest-source"), uid("uitest-product")])}); sourceTree = "<group>";')
target = obj('target', f'isa = PBXNativeTarget; name = Silverphase; productName = Silverphase; productReference = {product}; productType = "com.apple.product-type.application"; buildConfigurationList = {config_list}; buildPhases = ({script_phase},{source_phase},{resource_phase},{",".join(extension_phases)}); buildRules = (); dependencies = ({",".join(extension_dependencies)});')
test_ref = obj('uitest-source', 'isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = UITests/PhotoImportTests.swift; sourceTree = SOURCE_ROOT;')
test_build = obj('uitest-build', f'isa = PBXBuildFile; fileRef = {test_ref};')
test_product = obj('uitest-product', 'isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = SilverphaseUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR;')
test_sources = obj('uitest-sources', f'isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = ({test_build}); runOnlyForDeploymentPostprocessing = 0;')
test_config_ids = []
for name in ['Debug', 'Release']:
    settings = {
        'PRODUCT_NAME': 'SilverphaseUITests', 'PRODUCT_BUNDLE_IDENTIFIER': bundle_prefix + '.uitests',
        'SDKROOT': 'iphoneos', 'SUPPORTED_PLATFORMS': 'iphoneos iphonesimulator',
        'IPHONEOS_DEPLOYMENT_TARGET': '18.0', 'TARGETED_DEVICE_FAMILY': '1,2', 'ARCHS': 'arm64',
        'SWIFT_VERSION': '6.0', 'GENERATE_INFOPLIST_FILE': 'YES', 'TEST_TARGET_NAME': 'Silverphase',
        'CODE_SIGN_STYLE': 'Automatic', 'ALWAYS_SEARCH_USER_PATHS': 'NO',
    }
    if damage_lab and name == 'Debug':
        settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'SILVERPHASE_FILM_DAMAGE_LAB'
    test_config_ids.append(obj('uitest-config:' + name, 'isa = XCBuildConfiguration; name = ' + name + '; buildSettings = {' + ''.join(k + ' = ' + quote(v) + ';' for k,v in settings.items()) + '};'))
test_configs = obj('uitest-configs', f'isa = XCConfigurationList; buildConfigurations = ({",".join(test_config_ids)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
proxy = obj('uitest-proxy', f'isa = PBXContainerItemProxy; containerPortal = {uid("project")}; proxyType = 1; remoteGlobalIDString = {target}; remoteInfo = Silverphase;')
dependency = obj('uitest-dependency', f'isa = PBXTargetDependency; target = {target}; targetProxy = {proxy};')
test_target = obj('uitest-target', f'isa = PBXNativeTarget; name = SilverphaseUITests; productName = SilverphaseUITests; productReference = {test_product}; productType = "com.apple.product-type.bundle.ui-testing"; buildConfigurationList = {test_configs}; buildPhases = ({test_sources}); buildRules = (); dependencies = ({dependency});')
project_config_ids = [obj('project-config:' + name, 'isa = XCBuildConfiguration; name = ' + name + '; buildSettings = {};') for name in ['Debug', 'Release']]
project_configs = obj('project-configs', f'isa = XCConfigurationList; buildConfigurations = ({",".join(project_config_ids)}); defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;')
project = obj('project', f'isa = PBXProject; buildConfigurationList = {project_configs}; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = ({",".join(quote(locale) for locale in locales)},Base); mainGroup = {group}; projectDirPath = ""; projectRoot = ""; targets = ({target},{test_target},{",".join(extension_targets)}); attributes = {{LastUpgradeCheck = 2710; TargetAttributes = {{{target} = {{SystemCapabilities = {{com.apple.IncreasedMemoryLimit = {{enabled = 1;}};}};}};}};}};')
text = '// !$*UTF8*$!\n{ archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n' + '\n'.join(objects) + f'\n}}; rootObject = {project}; }}\n'
dest = root / project_name / 'project.pbxproj'
if '--check' in sys.argv:
    if not dest.exists() or dest.read_text() != text: sys.exit('iOS project needs regeneration')
else:
    dest.parent.mkdir(parents=True, exist_ok=True); dest.write_text(text)

scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2710" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Silverphase.app" BlueprintName="Silverphase" ReferencedContainer="container:{project_name}"/></BuildActionEntry>
<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_target}" BuildableName="SilverphaseUITests.xctest" BlueprintName="SilverphaseUITests" ReferencedContainer="container:{project_name}"/></BuildActionEntry>
</BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_target}" BuildableName="SilverphaseUITests.xctest" BlueprintName="SilverphaseUITests" ReferencedContainer="container:{project_name}"/></TestableReference></Testables></TestAction>
</Scheme>
'''
scheme_path = root / project_name / 'xcshareddata/xcschemes/SilverphaseUITests.xcscheme'
if '--check' in sys.argv:
    if not scheme_path.exists() or scheme_path.read_text() != scheme: sys.exit('iOS UI test scheme needs regeneration')
else:
    scheme_path.parent.mkdir(parents=True, exist_ok=True); scheme_path.write_text(scheme)

app_scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2710" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Silverphase.app" BlueprintName="Silverphase" ReferencedContainer="container:{project_name}"/></BuildActionEntry>
</BuildActionEntries></BuildAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" debugServiceExtension="internal" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Silverphase.app" BlueprintName="Silverphase" ReferencedContainer="container:{project_name}"/></BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Silverphase.app" BlueprintName="Silverphase" ReferencedContainer="container:{project_name}"/></BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/>
<ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>
'''
app_scheme_path = scheme_path.with_name('Silverphase.xcscheme')
if '--check' in sys.argv:
    if not app_scheme_path.exists() or app_scheme_path.read_text() != app_scheme: sys.exit('iOS app scheme needs regeneration')
else:
    app_scheme_path.write_text(app_scheme)
