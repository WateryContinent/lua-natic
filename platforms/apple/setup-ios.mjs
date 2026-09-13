// Original Lua-natic setup code. Upstream LOVE/SDL licenses remain in their sources.
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {execFileSync} from 'node:child_process';
const templates = path.dirname(fileURLToPath(import.meta.url));
if (!process.argv[2]) throw new Error('Usage: node platforms/apple/setup.mjs /path/to/xcode');
const root = path.resolve(process.argv[2]);
fs.mkdirSync(root, {recursive:true});
fs.mkdirSync(path.join(root,'downloads'), {recursive:true});
function download(name, url, extracted) {
    const dest = path.join(root,name);
    if (fs.existsSync(dest)) return;
    const archive = path.join(root,'downloads',name+'.tar.gz');
    execFileSync('/usr/bin/curl',['-fL','--retry','2',url,'-o',archive],{stdio:'inherit'});
    execFileSync('/usr/bin/tar',['-xzf',archive,'-C',root]);
    fs.renameSync(path.join(root,extracted),dest);
}
download('love','https://codeload.github.com/love2d/love/tar.gz/refs/tags/11.5','love-11.5');
download('apple-dependencies','https://codeload.github.com/love2d/love-apple-dependencies/tar.gz/refs/tags/11.5','love-apple-dependencies-11.5');
download('SDL','https://codeload.github.com/libsdl-org/SDL/tar.gz/refs/tags/release-2.28.5','SDL-release-2.28.5');
// Reject different SDL APIs rather than silently patching an incompatible version.
const version=fs.readFileSync(path.join(root,'SDL/include/SDL_version.h'),'utf8');
if (!/#define SDL_MINOR_VERSION\s+28\b/.test(version) || !/#define SDL_PATCHLEVEL\s+5\b/.test(version))
    throw new Error('This scene adapter requires SDL 2.28.5.');
const marker='Lua-natic: single-scene iOS lifecycle';
function patchFile(relative, edits) {
    const file=path.join(root,relative);
    let source=fs.readFileSync(file,'utf8');
    if (source.includes(marker)) return;
    for (const [needle,replacement] of edits) {
        if (!source.includes(needle)) throw new Error('Upstream source changed: '+relative+' / '+needle.slice(0,65));
        source=source.replace(needle,replacement);
    }
    fs.writeFileSync(file,'// '+marker+' (modified from upstream).\n'+source);
}
patchFile('SDL/src/video/uikit/SDL_uikitappdelegate.h', [
    ['@interface SDLLaunchScreenController', '#if !TARGET_OS_TV\nUIWindowScene *SDLUIKitGetWindowScene(void);\n#endif\n\n@interface SDLLaunchScreenController']
]);
const sceneCode=`
#if !TARGET_OS_TV
static UIWindowScene *lunaticScene;
static BOOL lunaticMainStarted;
UIWindowScene *SDLUIKitGetWindowScene(void) { return lunaticScene; }

@interface SDLUIKitDelegate (LunaticSceneLaunch)
- (void)postFinishLaunch;
- (void)sendDropFileForURL:(NSURL *)url;
@end

@interface LunaticSceneDelegate : NSObject <UIWindowSceneDelegate>
@property (nonatomic, strong) UIWindow *window;
@end
@implementation LunaticSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    lunaticScene = (UIWindowScene *)scene;
    // Keep the existing SDL window if UIKit reconnects this single scene.
    self.window = [[SDLUIKitDelegate sharedAppDelegate] window];
    if (self.window) {
        self.window.windowScene = lunaticScene;
        self.window.frame = lunaticScene.coordinateSpace.bounds;
    }
    // Deliver cold-launch URLs after SDL's event queue has initialized.
    if (options.URLContexts.count) {
        [self performSelector:@selector(deliverURLs:) withObject:options.URLContexts afterDelay:0.0];
    }
}
- (void)deliverURLs:(NSSet<UIOpenURLContext *> *)contexts
{
    if (!lunaticMainStarted) {
        [self performSelector:@selector(deliverURLs:) withObject:contexts afterDelay:0.1];
        return;
    }
    for (UIOpenURLContext *context in contexts)
        [[SDLUIKitDelegate sharedAppDelegate] sendDropFileForURL:context.URL];
}
- (void)sceneDidBecomeActive:(UIScene *)scene
{
    // SDL_main owns its loop. Enter it after UIKit's connection callback returns.
    if (scene == lunaticScene && !lunaticMainStarted)
        [[SDLUIKitDelegate sharedAppDelegate] performSelector:@selector(postFinishLaunch) withObject:nil afterDelay:0.0];
}
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)contexts
{
    [self deliverURLs:contexts];
}
- (void)sceneDidDisconnect:(UIScene *)scene
{
    if (scene == lunaticScene) lunaticScene = nil;
    self.window = nil;
}
@end
#endif

`;
patchFile('SDL/src/video/uikit/SDL_uikitappdelegate.m', [
    ['@implementation SDLUIKitDelegate {',sceneCode+'@implementation SDLUIKitDelegate {'],
    ['- (void)postFinishLaunch\n{',`- (void)postFinishLaunch
{
#if !TARGET_OS_TV
    if (!lunaticScene || lunaticScene.activationState != UISceneActivationStateForegroundActive || lunaticMainStarted) return;
    lunaticMainStarted = YES;
#endif`],
    ['#if SDL_IPHONE_LAUNCHSCREEN','#if SDL_IPHONE_LAUNCHSCREEN && TARGET_OS_TV'],
    ['- (UIWindow *)window',`#if !TARGET_OS_TV
- (UISceneConfiguration *)application:(UIApplication *)application configurationForConnectingSceneSession:(UISceneSession *)session options:(UISceneConnectionOptions *)options
{
    UISceneConfiguration *config = [[UISceneConfiguration alloc] initWithName:@"Lua-natic" sessionRole:session.role];
    config.delegateClass = LunaticSceneDelegate.class;
    return config;
}
#endif

- (UIWindow *)window`]
]);
patchFile('SDL/src/video/uikit/SDL_uikitwindow.m', [
    ['UIWindow *uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];',`UIWindow *uiwindow;
#if !TARGET_OS_TV
        UIWindowScene *scene = SDLUIKitGetWindowScene();
        if (!scene || scene.screen != data.uiscreen) {
            return SDL_SetError("Lua-natic requires a connected window scene on this display.");
        }
        uiwindow = [[SDL_uikitwindow alloc] initWithWindowScene:scene];
        uiwindow.frame = scene.coordinateSpace.bounds;
        ((id<UIWindowSceneDelegate>)scene.delegate).window = uiwindow;
#else
        uiwindow = [[SDL_uikitwindow alloc] initWithFrame:data.uiscreen.bounds];
#endif`]
]);
// Observe scene notifications instead of forwarding duplicate application events.
patchFile('SDL/src/video/uikit/SDL_uikitevents.m', [
    ['static BOOL UIKit_EventPumpEnabled = YES;',`#if !TARGET_OS_TV
#define UIApplicationDidBecomeActiveNotification UISceneDidActivateNotification
#define UIApplicationWillResignActiveNotification UISceneWillDeactivateNotification
#define UIApplicationDidEnterBackgroundNotification UISceneDidEnterBackgroundNotification
#define UIApplicationWillEnterForegroundNotification UISceneWillEnterForegroundNotification
#endif
static BOOL UIKit_EventPumpEnabled = YES;`]
]);
patchFile('love/src/common/ios.mm', [
    ['name:UIApplicationDidBecomeActiveNotification','name:UISceneDidActivateNotification'],
    ['name:UIApplicationWillEnterForegroundNotification','name:UISceneWillEnterForegroundNotification'],
    ['UIWindow *window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];',`UIWindowScene *scene = nil;
    for (UIScene *candidate in UIApplication.sharedApplication.connectedScenes) {
        if ([candidate isKindOfClass:UIWindowScene.class] && candidate.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene *)candidate;
            break;
        }
    }
    if (!scene) return @"";
    UIWindow *window = [[UIWindow alloc] initWithWindowScene:scene];`]
]);
function readPlist(file) { return JSON.parse(execFileSync('/usr/bin/plutil',['-convert','json','-o','-',file],{encoding:'utf8'})); }
function writePlist(file,data) { fs.writeFileSync(file,JSON.stringify(data)); execFileSync('/usr/bin/plutil',['-convert','xml1',file]); }
const projectDir=path.join(root,'love/platform/xcode');
const libFile=path.join(projectDir,'liblove.xcodeproj/project.pbxproj');
const lib=readPlist(libFile), lo=lib.objects;
const lt=Object.values(lo).find(o=>o.isa==='PBXNativeTarget'&&o.name==='liblove-ios');
const sdlref=Object.values(lo).find(o=>o.isa==='PBXFileReference'&&(o.path==='ios/libraries/SDL2.xcframework'||o.path==='libSDL2-luanatic.a'));
if (!lt || !sdlref) throw new Error('Expected LOVE 11.5 Xcode targets not found.');
Object.assign(sdlref,{lastKnownFileType:'archive.ar',name:'libSDL2-luanatic.a',path:'libSDL2-luanatic.a',sourceTree:'BUILT_PRODUCTS_DIR'});
const ids={target:'BBCCDD001122334455667701',phase:'BBCCDD001122334455667702',list:'BBCCDD001122334455667703',dep:'BBCCDD001122334455667704'};
lo[ids.phase]={isa:'PBXShellScriptBuildPhase',buildActionMask:2147483647,files:[],inputPaths:[],outputPaths:['$(BUILT_PRODUCTS_DIR)/libSDL2-luanatic.a'],name:'Build scene-aware SDL2',runOnlyForDeploymentPostprocessing:0,alwaysOutOfDate:1,shellPath:'/bin/bash',shellScript:'"$SRCROOT/../../../scripts/build-sdl2.sh"\n'};
const configIds=[];
for(const [index,name] of ['Debug','Release','Distribution'].entries()) {
    const id='BBCCDD00112233445566771'+index; configIds.push(id);
    lo[id]={isa:'XCBuildConfiguration',name,buildSettings:{SDKROOT:'iphoneos',SUPPORTED_PLATFORMS:'iphoneos',IPHONEOS_DEPLOYMENT_TARGET:'15.0',ENABLE_USER_SCRIPT_SANDBOXING:'NO',SKIP_INSTALL:'YES'}};
}
lo[ids.list]={isa:'XCConfigurationList',buildConfigurations:configIds,defaultConfigurationIsVisible:0,defaultConfigurationName:'Release'};
lo[ids.target]={isa:'PBXAggregateTarget',name:'lua-natic-sdl2',productName:'lua-natic-sdl2',buildConfigurationList:ids.list,buildPhases:[ids.phase],dependencies:[]};
lo[ids.dep]={isa:'PBXTargetDependency',target:ids.target};
if(!lt.dependencies.includes(ids.dep)) lt.dependencies.push(ids.dep);
if(!lo[lib.rootObject].targets.includes(ids.target)) lo[lib.rootObject].targets.push(ids.target);
function addHeaders(settings) {
    let paths=settings.HEADER_SEARCH_PATHS || ['$(inherited)'];
    if(!Array.isArray(paths)) paths=[paths];
    const header='$(SRCROOT)/../../../SDL/include';
    if(!paths.includes(header)) paths.unshift(header);
    settings.HEADER_SEARCH_PATHS=paths;
}
for(const o of Object.values(lo)) if(o.isa==='XCBuildConfiguration') o.buildSettings.IPHONEOS_DEPLOYMENT_TARGET='15.0';
for(const id of lo[lt.buildConfigurationList].buildConfigurations) { addHeaders(lo[id].buildSettings); lo[id].buildSettings.SUPPORTED_PLATFORMS='iphoneos'; }
writePlist(libFile,lib);
const appFile=path.join(projectDir,'love.xcodeproj/project.pbxproj');
const app=readPlist(appFile), ao=app.objects;
const [appId,at]=Object.entries(ao).find(([id,o])=>o.isa==='PBXNativeTarget'&&o.name==='love-ios');
for(const o of Object.values(ao)) if(o.isa==='XCBuildConfiguration') o.buildSettings.IPHONEOS_DEPLOYMENT_TARGET='15.0';
for(const id of ao[at.buildConfigurationList].buildConfigurations) {
    const s=ao[id].buildSettings;
    addHeaders(s);
    Object.assign(s,{PRODUCT_NAME:'Lua-natic',CODE_SIGN_STYLE:'Automatic',SUPPORTED_PLATFORMS:'iphoneos',SUPPORTS_MACCATALYST:'NO',SUPPORTS_MAC_DESIGNED_FOR_IPHONE_IPAD:'NO',ENABLE_USER_SCRIPT_SANDBOXING:'NO',GCC_C_LANGUAGE_STANDARD:'gnu99'});
    if(!s.PRODUCT_BUNDLE_IDENTIFIER || s.PRODUCT_BUNDLE_IDENTIFIER==='org.love2d.love') s.PRODUCT_BUNDLE_IDENTIFIER='org.lua-natic.game';
    // Static SDL archives do not carry CMake's system link dependencies into Xcode.
    let flags=s.OTHER_LDFLAGS || ['$(inherited)'];
    if(!Array.isArray(flags)) flags=[flags];
    if(!flags.includes('CoreBluetooth')) flags.push('-framework','CoreBluetooth');
    if(!flags.includes('-liconv')) flags.push('-liconv');
    s.OTHER_LDFLAGS=flags;
}
const bundlePhase='AABBCCDD0011223344556677';
ao[bundlePhase]={isa:'PBXShellScriptBuildPhase',buildActionMask:2147483647,files:[],inputPaths:[],outputPaths:[],name:'Bundle Lua game',runOnlyForDeploymentPostprocessing:0,alwaysOutOfDate:1,shellPath:'/bin/sh',shellScript:'"$SRCROOT/../../../scripts/embed-game.sh"\n'};
if(!at.buildPhases.includes(bundlePhase)) at.buildPhases.push(bundlePhase);
writePlist(appFile,app);
const plistFile=path.join(projectDir,'ios/love-ios.plist');
const plist=readPlist(plistFile);
plist.UIApplicationSceneManifest={UIApplicationSupportsMultipleScenes:false,UISceneConfigurations:{UIWindowSceneSessionRoleApplication:[{UISceneConfigurationName:'Lua-natic',UISceneDelegateClassName:'LunaticSceneDelegate'}]}};
writePlist(plistFile,plist);
const libs=path.join(projectDir,'ios/libraries');
if(!fs.existsSync(libs)) fs.symlinkSync('../../../../apple-dependencies/iOS/libraries',libs);
fs.mkdirSync(path.join(root,'scripts'),{recursive:true});
for(const name of ['embed-game.sh','build-sdl2.sh']) { const dest=path.join(root,'scripts',name); fs.copyFileSync(path.join(templates,'scripts',name),dest); fs.chmodSync(dest,0o755); }
fs.copyFileSync(path.join(templates,'build.sh'),path.join(root,'build.sh')); fs.chmodSync(path.join(root,'build.sh'),0o755);
if(!fs.existsSync(path.join(root,'game'))) fs.cpSync(path.join(templates,'game'),path.join(root,'game'),{recursive:true});
const workspace=path.join(root,'Lua-natic.xcworkspace');
fs.mkdirSync(path.join(workspace,'xcshareddata/xcschemes'),{recursive:true});
fs.writeFileSync(path.join(workspace,'contents.xcworkspacedata'),'<?xml version="1.0" encoding="UTF-8"?>\n<Workspace version="1.0"><FileRef location="group:love/platform/xcode/love.xcodeproj"/></Workspace>\n');
const br=`<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="${appId}" BuildableName="Lua-natic.app" BlueprintName="love-ios" ReferencedContainer="container:love/platform/xcode/love.xcodeproj"/>`;
const scheme=path.join(workspace,'xcshareddata/xcschemes/Lua-natic iOS.xcscheme');
if(!fs.existsSync(scheme)) fs.writeFileSync(scheme,`<?xml version="1.0" encoding="UTF-8"?>\n<Scheme LastUpgradeVersion="2700" version="1.3"><BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES">${br}</BuildActionEntry></BuildActionEntries></BuildAction><LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO"><BuildableProductRunnable runnableDebuggingMode="0">${br}</BuildableProductRunnable></LaunchAction><ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" useCustomWorkingDirectory="NO"><BuildableProductRunnable runnableDebuggingMode="0">${br}</BuildableProductRunnable></ProfileAction><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/></Scheme>\n`);
console.log('Ready to open: '+workspace+'\nNo build or device launch performed.');
