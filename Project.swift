import ProjectDescription
import ProjectDescriptionHelpers
import CoreSpotlight

let appShortVersion: Plist.Value = "1.4.0"
let appBuildVersion: Plist.Value = "20"
let sharedEntitlements: [String: Plist.Value] = [
    "com.apple.security.application-groups": ["group.com.jibunkit.shared"],
]
let appBuild = try EnabledFeatureBuildRequirements.app.compose(infoPlist: [
    "CFBundleDisplayName": "JibunKit", "CFBundleShortVersionString": appShortVersion,
    "CFBundleVersion": appBuildVersion, "JibunKitAppGroup": "group.com.jibunkit.shared",
    "CFBundleAllowMixedLocalizations": true,
    "JibunKitOriginalBundleIdentifier": "com.jibunkit.app",
    "LSSupportsOpeningDocumentsInPlace": true,
    "CFBundleDocumentTypes": [[
        "CFBundleTypeName": "JibunKit Incoming File",
        "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Alternate",
        "LSItemContentTypes": ["public.data"],
    ]],
    "UILaunchScreen": [:],
    "UIApplicationSceneManifest": ["UIApplicationSupportsMultipleScenes": true],
    "NSUserActivityTypes": [.string(CSSearchableItemActionType), .string(CSQueryContinuationActionType)],
    "CoreSpotlightContinuation": true,
    "NSFaceIDUsageDescription": "Unlocks the mini apps you locked.",
    "CFBundleURLTypes": [[
        "CFBundleURLName": "com.jibunkit.app.mini-app",
        "CFBundleURLSchemes": ["jibunkit"],
    ]],
], entitlements: sharedEntitlements, modules: ModuleFeatures.appRequirements, localizedInfoPlist: [
    "en": ["CFBundleDisplayName": "JibunKit", "NSFaceIDUsageDescription": "Unlocks the mini apps you locked."],
    "ja": ["CFBundleDisplayName": "JibunKit", "NSFaceIDUsageDescription": "ロックしたミニアプリを開くために使います。"],
])
let widgetBuild = try EnabledFeatureBuildRequirements.widget.compose(infoPlist: [
    "CFBundleShortVersionString": appShortVersion, "CFBundleVersion": appBuildVersion,
    "JibunKitAppGroup": "group.com.jibunkit.shared",
    "CFBundleAllowMixedLocalizations": true,
    "NSExtension": ["NSExtensionPointIdentifier": "com.apple.widgetkit-extension"],
], entitlements: sharedEntitlements, modules: ModuleFeatures.widgetRequirements, localizedInfoPlist: [
    "en": ["CFBundleDisplayName": "JibunKit Widget"],
    "ja": ["CFBundleDisplayName": "JibunKitウィジェット"],
])

try FeatureAppShortcuts.writeProvider([
    FeatureAppShortcuts(owner: "counter", imports: [],
        sourceFile: "Sources/CounterIntegration/AppShortcuts.swift.fragment"),
] + ModuleFeatures.appShortcuts, to: "GeneratedFeatureSources/JibunKitShortcuts.swift")
try ModuleFeatures.writeSources(registry: "GeneratedFeatureSources/ModuleFeatureRegistry.swift",
                                widgets: "GeneratedWidgetSources/ModuleWidgets.swift")

let generatedFeatureResources = "GeneratedFeatureResources"
try appBuild.writeLocalizedInfoPlistStrings(to: "\(generatedFeatureResources)/App")
if ModuleFeatures.hasWidgets {
    try widgetBuild.writeLocalizedInfoPlistStrings(to: "\(generatedFeatureResources)/Widget")
}

let actionBuild = try EnabledFeatureBuildRequirements.action?.compose(infoPlist: [
    "CFBundleDisplayName": "JibunKitへ保存", "CFBundleShortVersionString": appShortVersion,
    "CFBundleVersion": appBuildVersion, "JibunKitAppGroup": "group.com.jibunkit.shared",
    "NSExtension": [
        "NSExtensionPointIdentifier": "com.apple.ui-services",
        "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).ActionViewController",
        "NSExtensionAttributes": [
            "NSExtensionActivationRule": "extensionItems.@count > 0 AND SUBQUERY(extensionItems, $item, $item.attachments.@count > 0 AND SUBQUERY($item.attachments, $attachment, ANY $attachment.registeredTypeIdentifiers UTI-CONFORMS-TO 'public.data').@count == $item.attachments.@count).@count == extensionItems.@count",
        ],
    ],
], entitlements: sharedEntitlements, localizedInfoPlist: [
    "en": ["CFBundleDisplayName": "Save to JibunKit"],
    "ja": ["CFBundleDisplayName": "JibunKitへ保存"],
])
try actionBuild?.writeLocalizedInfoPlistStrings(to: "\(generatedFeatureResources)/Action")
let actionDependencies: [TargetDependency] = actionBuild == nil ? [] : [.target(name: "JibunKitAction-Extension")]
let actionTargets: [Target]
if let actionBuild {
    actionTargets = [.target(
        name: "JibunKitAction-Extension", destinations: .iOS, product: .appExtension,
        bundleId: "com.jibunkit.app.Action", deploymentTargets: .iOS("26.0"),
        infoPlist: .extendingDefault(with: actionBuild.infoPlist),
        sources: ["Sources/JibunKitAction/**", "Sources/JibunKitIncomingExtensionUI/**"],
        resources: ["GeneratedFeatureResources/Action/**", "Sources/JibunKitIncomingExtensionUI/Resources/**"],
        entitlements: .dictionary(actionBuild.entitlements),
        dependencies: [.package(product: "JibunKitCore")],
        settings: .settings(base: ["APPLICATION_EXTENSION_API_ONLY": "YES"])
    )]
} else {
    actionTargets = []
}

// Each optional extension consumes another App ID when signing, so none is
// included unless a Feature needs it.
var notificationDependencies: [TargetDependency] = []
var notificationTargets: [Target] = []
if let serviceBuild = try EnabledFeatureBuildRequirements.notificationService?.compose(infoPlist: [
    "CFBundleDisplayName": "JibunKit Notification Service", "CFBundleShortVersionString": appShortVersion,
    "CFBundleVersion": appBuildVersion, "JibunKitAppGroup": "group.com.jibunkit.shared",
    "NSExtension": [
        "NSExtensionPointIdentifier": "com.apple.usernotifications.service",
        "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).NotificationService",
    ],
], entitlements: sharedEntitlements) {
    notificationDependencies.append(.target(name: "JibunKitNotificationService-Extension"))
    notificationTargets.append(.target(
        name: "JibunKitNotificationService-Extension", destinations: .iOS, product: .appExtension,
        bundleId: "com.jibunkit.app.NotificationService", deploymentTargets: .iOS("26.0"),
        infoPlist: .extendingDefault(with: serviceBuild.infoPlist),
        sources: ["Sources/JibunKitNotificationService/**"],
        entitlements: .dictionary(serviceBuild.entitlements),
        dependencies: [.package(product: "JibunKitCore")],
        settings: .settings(base: ["APPLICATION_EXTENSION_API_ONLY": "YES"])
    ))
}
if let content = EnabledFeatureBuildRequirements.notificationContent {
    precondition(!content.categories.isEmpty, "A notification content extension needs at least one category.")
    let contentBuild = try content.build.compose(infoPlist: [
        "CFBundleDisplayName": "JibunKit Notification Content", "CFBundleShortVersionString": appShortVersion,
        "CFBundleVersion": appBuildVersion, "JibunKitAppGroup": "group.com.jibunkit.shared",
        "NSExtension": [
            "NSExtensionPointIdentifier": "com.apple.usernotifications.content-extension",
            "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).NotificationContentViewController",
            "NSExtensionAttributes": [
                "UNNotificationExtensionCategory": .array(content.categories.map { .string($0) }),
                "UNNotificationExtensionInitialContentSizeRatio": 1,
            ],
        ],
    ], entitlements: sharedEntitlements)
    notificationDependencies.append(.target(name: "JibunKitNotificationContent-Extension"))
    notificationTargets.append(.target(
        name: "JibunKitNotificationContent-Extension", destinations: .iOS, product: .appExtension,
        bundleId: "com.jibunkit.app.NotificationContent", deploymentTargets: .iOS("26.0"),
        infoPlist: .extendingDefault(with: contentBuild.infoPlist),
        sources: ["Sources/JibunKitNotificationContent/**"],
        entitlements: .dictionary(contentBuild.entitlements),
        dependencies: [.package(product: "JibunKitCore")],
        settings: .settings(base: ["APPLICATION_EXTENSION_API_ONLY": "YES"])
    ))
}

let project = ModuleFeatures.makeProject(
    name: "JibunKit",
    packages: [.package(path: ".")] + ModuleFeatures.packages,
    settings: .settings(base: ["SWIFT_VERSION": "6.0"]),
    targets: [
        .target(
            name: "FilePickerComparison", destinations: .iOS, product: .app,
            bundleId: "com.jibunkit.file-picker-comparison", deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: ["UILaunchScreen": [:]]),
            sources: ["Tests/FilePickerComparison/**"]
        ),
        .target(
            name: "FilePickerComparisonUITests", destinations: .iOS, product: .uiTests,
            bundleId: "com.jibunkit.file-picker-comparison-tests", deploymentTargets: .iOS("26.0"),
            infoPlist: .default, sources: ["Tests/FilePickerComparisonUITests/**"],
            dependencies: [.target(name: "FilePickerComparison")]
        ),
        .target(
            name: "BackupHarness", destinations: .iOS, product: .app,
            bundleId: "com.jibunkit.backup-harness", deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: ["UILaunchScreen": [:]]),
            sources: ["Tests/BackupHarness/**", "Sources/JibunKit/BackupScreen.swift", "Sources/JibunKit/BackupDocument.swift"],
            resources: ["Sources/JibunKit/Resources/*.lproj/**"],
            dependencies: [.package(product: "JibunKitCore"), .package(product: "JibunKitBackup"), .package(product: "CounterFeature"), .package(product: "ReminderFeature")]
        ),
        .target(
            name: "JibunKit-App", destinations: .iOS, product: .app,
            bundleId: "com.jibunkit.app", deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: appBuild.infoPlist),
            sources: .sourceFilesList(globs: ["Sources/JibunKit/**", "GeneratedFeatureSources/**"] + ModuleFeatures.appSources),
            resources: ["GeneratedFeatureResources/App/**", "Sources/JibunKit/Resources/**"],
            entitlements: .dictionary(appBuild.entitlements),
            dependencies: [.package(product: "JibunKitCore"), .package(product: "JibunKitBackup"), .package(product: "CounterFeature"),
                           .package(product: "ReminderFeature"), .package(product: "CounterIntegration"),
                           .package(product: "ReminderIntegration"), .target(name: "JibunKitWidget-Extension"),
                           .target(name: "JibunKitShare-Extension")] + actionDependencies + notificationDependencies
                + ModuleFeatures.appDependencies,
            settings: .settings(base: ["ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon"])
        ),
        .target(
            name: "JibunKitWidget-Extension", destinations: .iOS, product: .appExtension,
            bundleId: "com.jibunkit.app.Widget", deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: widgetBuild.infoPlist),
            sources: .sourceFilesList(globs: ["Sources/JibunKitWidget/**", "GeneratedWidgetSources/**"] + ModuleFeatures.widgetSources),
            resources: ["GeneratedFeatureResources/Widget/**", "Sources/JibunKitWidget/Resources/**"],
            entitlements: .dictionary(widgetBuild.entitlements),
            dependencies: [.package(product: "CounterFeature"), .package(product: "JibunKitCore")] + ModuleFeatures.widgetDependencies,
            settings: .settings(base: ["APPLICATION_EXTENSION_API_ONLY": "YES"])
        ),
        .target(
            name: "JibunKitShare-Extension", destinations: .iOS, product: .appExtension,
            bundleId: "com.jibunkit.app.Share", deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: [
                "CFBundleDisplayName": "JibunKit", "CFBundleShortVersionString": appShortVersion, "CFBundleVersion": appBuildVersion,
                "JibunKitAppGroup": "group.com.jibunkit.shared",
                "NSExtension": [
                    "NSExtensionPointIdentifier": "com.apple.share-services",
                    "NSExtensionPrincipalClass": "$(PRODUCT_MODULE_NAME).ShareViewController",
                    "NSExtensionAttributes": [
                        "NSExtensionActivationRule": "extensionItems.@count > 0 AND SUBQUERY(extensionItems, $item, $item.attachments.@count > 0 AND SUBQUERY($item.attachments, $attachment, ANY $attachment.registeredTypeIdentifiers UTI-CONFORMS-TO 'public.data').@count == $item.attachments.@count).@count == extensionItems.@count",
                    ],
                ],
            ]),
            sources: ["Sources/JibunKitShare/**", "Sources/JibunKitIncomingExtensionUI/**"],
            resources: ["Sources/JibunKitIncomingExtensionUI/Resources/**"],
            entitlements: .dictionary(sharedEntitlements),
            dependencies: [.package(product: "JibunKitCore")],
            settings: .settings(base: ["APPLICATION_EXTENSION_API_ONLY": "YES"])
        ),
        .target(
            name: "MigrationUITests", destinations: .iOS, product: .uiTests,
            bundleId: "com.jibunkit.migration-tests", deploymentTargets: .iOS("26.0"),
            infoPlist: .default, sources: ["UITests/**"],
            dependencies: [.target(name: "JibunKit-App")]
        ),
        .target(
            name: "IncomingNativeTests", destinations: .iOS, product: .unitTests,
            bundleId: "com.jibunkit.incoming-tests", deploymentTargets: .iOS("26.0"),
            infoPlist: .default,
            sources: ["Tests/JibunKitCoreTests/MiniAppIncoming*.swift"],
            dependencies: [.target(name: "JibunKit-App"), .package(product: "JibunKitCore")]
        ),
        .target(
            name: "CounterExample", destinations: .iOS, product: .app,
            bundleId: "com.jibunkit.counterexample", deploymentTargets: .iOS("26.0"),
            infoPlist: .extendingDefault(with: ["UILaunchScreen": [:]]),
            sources: ["Examples/Counter/**"],
            dependencies: [.package(product: "CounterFeature"), .package(product: "JibunKitCore")]
        ),
    ] + actionTargets + notificationTargets,
    schemes: [
        .scheme(name: "FilePickerComparisonUITests", shared: true,
                buildAction: .buildAction(targets: ["FilePickerComparison"]),
                testAction: .targets(["FilePickerComparisonUITests"], configuration: .debug)),
        .scheme(name: "IncomingNativeTests", shared: true,
                buildAction: .buildAction(targets: ["JibunKit-App"]),
                testAction: .targets(["IncomingNativeTests"], configuration: .debug)),
        .scheme(name: "MigrationUITests", shared: true,
                buildAction: .buildAction(targets: ["JibunKit-App"]),
                testAction: .targets(["MigrationUITests"], configuration: .debug)),
    ],
    // Code reads strings and assets through SwiftUI and String(localized:).
    // Generated accessors would also turn English keys into Swift names.
    resourceSynthesizers: []
)
