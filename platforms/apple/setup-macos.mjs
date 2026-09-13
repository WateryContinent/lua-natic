import fs from 'node:fs';
import path from 'node:path';
import { execFileSync } from 'node:child_process';
const root = path.resolve(process.argv[2]);
const projectDir = path.join(root, 'love/platform/xcode');
const read = p => JSON.parse(execFileSync('/usr/bin/plutil', ['-convert', 'json', '-o', '-', p], { encoding: 'utf8' }));
const write = (p, data) => { fs.writeFileSync(p, JSON.stringify(data)); execFileSync('/usr/bin/plutil', ['-convert', 'xml1', p]); };
const file = path.join(projectDir, 'love.xcodeproj/project.pbxproj');
const project = read(file);
const objects = project.objects;
for (const app of Object.values(objects)) {
    if (app.isa !== 'PBXNativeTarget' || !['love-macosx', 'love-ios'].includes(app.name)) continue;
    for (const config of objects[app.buildConfigurationList].buildConfigurations) {
        const settings = objects[config].buildSettings;
        if ([undefined, 'iOS AppIcon', 'OS X AppIcon'].includes(settings.ASSETCATALOG_COMPILER_APPICON_NAME)) {
            settings.ASSETCATALOG_COMPILER_APPICON_NAME = 'LuaNaticCryptid1';
        }
    }
}
const [id, target] = Object.entries(objects).find(([, o]) => o.isa === 'PBXNativeTarget' && o.name === 'love-macosx');
for (const config of objects[target.buildConfigurationList].buildConfigurations) {
    const settings = objects[config].buildSettings;
    settings.PRODUCT_NAME = 'Lua-natic';
    settings.PRODUCT_BUNDLE_IDENTIFIER = 'org.lua-natic.game';
    settings.ENABLE_USER_SCRIPT_SANDBOXING = 'NO';
}
const phase = 'AABBCCDD0011223344556688';
objects[phase] = { isa: 'PBXShellScriptBuildPhase', buildActionMask: '2147483647', files: [], inputPaths: [], outputPaths: [],
    name: 'Bundle Lua game', runOnlyForDeploymentPostprocessing: '0', shellPath: '/bin/sh',
    shellScript: '"$SRCROOT/../../../scripts/embed-game.sh"\n' };
if (!target.buildPhases.includes(phase)) target.buildPhases.push(phase);
write(file, project);
const frameworks = path.join(projectDir, 'macosx/Frameworks');
if (!fs.existsSync(frameworks)) fs.symlinkSync('../../../../apple-dependencies/macOS/Frameworks', frameworks);
const iosPlist = path.join(projectDir, 'ios/love-ios.plist');
const plist = read(iosPlist);
plist.UISupportedInterfaceOrientations = ['UIInterfaceOrientationLandscapeLeft', 'UIInterfaceOrientationLandscapeRight'];
plist['UISupportedInterfaceOrientations~ipad'] = plist.UISupportedInterfaceOrientations;
plist.UIRequiresFullScreen = true;
write(iosPlist, plist);
const schemeDir = path.join(root, 'Lua-natic.xcworkspace/xcshareddata/xcschemes');
fs.mkdirSync(schemeDir, { recursive: true });
const ref = `<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="${id}" BuildableName="Lua-natic.app" BlueprintName="love-macosx" ReferencedContainer="container:love/platform/xcode/love.xcodeproj"/>`;
fs.writeFileSync(path.join(schemeDir, 'Lua-natic macOS.xcscheme'), `<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="1600" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="NO" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">${ref}</BuildActionEntry></BuildActionEntries></BuildAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0">${ref}</BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0">${ref}</BuildableProductRunnable></ProfileAction>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>\n`);
console.log('Apple workspace ready: macOS and physical iOS devices. No build was run.');
