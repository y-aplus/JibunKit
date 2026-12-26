# Locking a mini app

Turn on **Lock** for a mini app under **Manage Mini Apps**. JibunKit then asks for Face ID, Touch ID or the device passcode every time that mini app opens. Turning the lock on or off asks too.

It is a privacy screen for someone who holds your unlocked iPhone. It doesn't encrypt data, and it isn't a sandbox: other Features' code in the same app can still read what they could read before.

## What is locked

| Surface | With the lock on |
| --- | --- |
| Opening from the list, the switch menu, a link, a notification, a Spotlight result, a quick action, a widget, a shortcut or Handoff | Asks first. The mini app's screen isn't created until you unlock it, and then the requested page opens. |
| Leaving for the list or another mini app | Locks again. |
| JibunKit in the background | Locks again. The mini app's screen stays in memory, so unsaved input remains unless iOS ends the app. |
| App switcher, Control Center and system prompts | A cover hides the screen, including its sheets. It doesn't ask again unless JibunKit went to the background. |
| Several windows on iPad | Each window asks for itself. |
| Exporting a backup that includes it | Asks first. **The exported file isn't encrypted or locked.** |
| Restoring a backup, disabling, deleting | Doesn't ask. Deleting the mini app's data also turns off its lock. |
| Widgets, Live Activities, notifications, Spotlight results, and what a shortcut or Siri returns | **Not hidden.** Turn them off in the mini app or in iOS when they show private data. |
| Background work, sound and alarms | Continue. |
| Its name and icon in the list, widgets and quick actions | Not hidden. |

Without a device passcode nobody can be authenticated, so a lock can't be turned on. If you remove the passcode later, a locked mini app stays closed until you set one again. The choice of locked mini apps is stored on the device and isn't part of a backup.

## For Feature authors

A Feature needs no change. Its root view isn't created while it is locked, so `onHostLaunch`, notification actions, background tasks and App Intents must not depend on the view, as is already the case for a mini app that isn't open.

The host declares `NSFaceIDUsageDescription`. A Feature that uses Face ID itself and declares different text stops the build until the host states the agreed text in `infoPlistResolutions` and `localizedInfoPlistResolutions` ([build requirements](feature-build-requirements.md)).
