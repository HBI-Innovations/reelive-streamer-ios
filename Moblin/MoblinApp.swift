import SwiftUI

@main
struct MoblinApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject var model: Model
    @StateObject var reLiveAuth = ReLiveAuthManager.shared
    static var globalModel: Model?

    init() {
        MoblinApp.globalModel = Model()
        _model = StateObject(wrappedValue: MoblinApp.globalModel!)
    }

    var body: some Scene {
        WindowGroup {
            Group {
                if !reLiveAuth.isLoggedIn {
                    ReLiveLoginView(auth: reLiveAuth)
                } else if reLiveAuth.selectedTable == nil {
                    ReLiveTableView(auth: reLiveAuth)
                } else {
                    MainView(
                        webBrowserController: model.webBrowserController,
                        streamView: StreamView(
                            show: model.show,
                            cameraPreviewView: CameraPreviewView(model: model),
                            streamPreviewView: StreamPreviewView(model: model)
                        ),
                        createStreamWizard: model.createStreamWizard,
                        toast: model.toast,
                        orientation: model.orientation,
                        quickButtons: model.database.quickButtonsGeneral
                    )
                    .background(.black)
                    .onAppear {
                        configureRtmpFromTable()
                        // Tisch-Handy: Taste freischalten, Aufträge vom Server abholen
                        ReLiveDevice.shared.start(model: model)
                        // Liegengebliebene Replays nachholen, sobald die App oben ist
                        ReLiveReplayUploader.shared.syncPending(model.replaysStorage.database.replays)
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
                            model.resetSelectedScene(changeScene: false, attachCamera: false)
                            model.sceneUpdated()
                        }
                    }
                }
            }
            .environmentObject(model)
        }
    }

    private func configureRtmpFromTable() {
        guard let table = reLiveAuth.selectedTable,
              let config = table.stream_config else { return }

        // RTMP URL setzen
        let fullUrl = "\(config.rtmp_url)/\(config.stream_key)"
        let streamName = table.name
        let activeStream: SettingsStream
        if let existing = model.database.streams.first(where: { $0.name == streamName }) {
            existing.url = fullUrl
            activeStream = existing
        } else {
            let newStream = SettingsStream(name: streamName)
            newStream.url = fullUrl
            newStream.codec = .h264avc // REELIVE: neue Tische senden H.264 (spielt überall)
            model.database.streams.append(newStream)
            activeStream = newStream
        }
        model.setCurrentStream(stream: activeStream)
        activeStream.replay.enabled = true
        activeStream.backgroundStreaming = true

        // Overlay-Widget in DB und Scene eintragen (kein sceneUpdated — Moblin macht das selbst)
        if let overlayUrl = config.overlay_url, !overlayUrl.isEmpty {
            let browserWidgets = model.database.widgets.filter { $0.type == .browser }
            let widget: SettingsWidget
            if let existing = browserWidgets.first(where: { $0.name == "ReLive Overlay" }) ?? browserWidgets.first {
                existing.browser.url = overlayUrl
                // Gratisversion: Einblendung immer an
                existing.enabled = true
                widget = existing
            } else {
                let newWidget = SettingsWidget(name: "ReLive Overlay")
                newWidget.type = .browser
                newWidget.browser.url = overlayUrl
                newWidget.browser.width = 1920
                newWidget.browser.height = 1080
                newWidget.browser.baseFps = 15.0
                model.database.widgets.append(newWidget)
                widget = newWidget
            }
            for scene in model.database.scenes {
                let alreadyInScene = scene.widgets.contains { $0.widgetId == widget.id }
                if !alreadyInScene {
                    scene.widgets.append(SettingsSceneWidget(widgetId: widget.id))
                }
            }
        }

        model.storeSettings()
        model.objectWillChange.send()
    }
}

struct ExternalScreenContentView: View {
    @StateObject var model: Model

    init() {
        _model = StateObject(wrappedValue: MoblinApp.globalModel!)
    }

    var body: some View {
        ExternalDisplayView(externalDisplay: model.externalDisplay)
            .ignoresSafeArea()
            .environmentObject(model)
    }
}

class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let model = MoblinApp.globalModel else {
            return
        }
        model.handleSettingsUrls(urls: connectionOptions.urlContexts)
        guard let windowScene = (scene as? UIWindowScene) else {
            return
        }
        if session.role == .windowExternalDisplayNonInteractive {
            model.externalMonitorConnected(windowScene: windowScene)
        }
        #if targetEnvironment(macCatalyst)
        if let titlebar = windowScene.titlebar {
            titlebar.titleVisibility = .hidden
        }
        #endif
    }

    func sceneDidDisconnect(_: UIScene) {
        guard let model = MoblinApp.globalModel else {
            return
        }
        model.externalMonitorDisconnected()
        #if targetEnvironment(macCatalyst)
        model.storeSettings()
        model.replaysStorage.store()
        exit(EXIT_SUCCESS)
        #endif
    }

    func scene(_: UIScene, openURLContexts urlContexts: Set<UIOpenURLContext>) {
        MoblinApp.globalModel?.handleSettingsUrls(urls: urlContexts)
    }
}

class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientationLock: UIInterfaceOrientationMask = .landscape {
        didSet {
            for scene in UIApplication.shared.connectedScenes {
                if let windowScene = scene as? UIWindowScene {
                    windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: orientationLock))
                    windowScene.windows.first?.rootViewController?
                        .setNeedsUpdateOfSupportedInterfaceOrientations()
                }
            }
        }
    }

    func application(
        _: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options _: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let sceneConfig = UISceneConfiguration(
            name: nil,
            sessionRole: connectingSceneSession.role
        )
        sceneConfig.delegateClass = SceneDelegate.self
        return sceneConfig
    }

    func application(
        _: UIApplication,
        willFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        true
    }

    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        true
    }

    func application(_: UIApplication,
                     supportedInterfaceOrientationsFor _: UIWindow?) -> UIInterfaceOrientationMask
    {
        #if targetEnvironment(macCatalyst)
        return .all
        #else
        return AppDelegate.orientationLock
        #endif
    }
}
