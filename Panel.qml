import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window as QW
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Ui
import "Model.js" as Model

// The phone panel: who is connected and how charged, four quick actions, what
// the phone is playing, and the phone's notifications with reply and dismiss.
//
// Keyboard: j/k (or arrows) move between rows, h/l along the shortcuts or the
// media carousel, Enter activates (play/pause on media), [/] skip track, x
// dismisses a notification, r replies, -/= phone volume, ,/. seek 10 s, s opens
// settings. Esc closes (or leaves settings), Tab moves to the next bar panel.
Panel {
  id: root
  moduleName: "sceny.devices"
  ipcTarget: "sceny.devices"
  manageIpc: false

  property var anchorItem: null
  property var hostWidget: null
  property var phone: null
  property bool openedFromHotkey: false

  readonly property var barIdentity: hostWidget || root
  readonly property var snapshot: phone ? phone.snapshot : null
  readonly property var device: phone ? phone.device : null
  readonly property bool reachable: phone ? phone.reachable : false
  readonly property var players: phone ? phone.players : []
  readonly property var volumePlayer: phone ? phone.volumePlayer : null
  readonly property var notifications: phone ? phone.notifications : []
  // The notifications drawn: the device's, except when the last one goes.
  // Then the rows fade, the section folds closed, and only then is it gone
  // (as the Gallery's tiles do): no vanishing. Another device's list is
  // never held.
  property var heldNotes: []
  property string heldNotesDevice: ""
  property bool notesFading: false
  property bool notesClosing: false
  readonly property var shownNotes: notifications.length > 0 || heldNotes.length === 0 ? notifications : heldNotes
  // The notifications as the phone stacks them (#435): the groups, which of
  // them are open (memory only), and the rows the keyboard walks.
  readonly property var notifGroups: Model.groupNotifications(shownNotes)
  property var openGroups: ({})
  readonly property var notifRows: Model.notificationRows(notifGroups, openGroups)
  readonly property var notifBases: Model.groupBases(notifGroups, openGroups)
  onNotifRowsChanged: ensureCursor()
  onNotificationsChanged: {
    if (notifications.length > 0) openGroups = Model.pruneExpanded(openGroups, Model.groupNotifications(notifications))
    ensureCursor()
    clearReadNotifications()
    var id = device ? String(device.id) : ""
    if (notifications.length > 0) {
      notesLeave.stop(); notesClose.stop()
      notesFading = false; notesClosing = false
      heldNotes = notifications; heldNotesDevice = id
    } else if (heldNotes.length > 0 && !notesFading) {
      if (opened && id === heldNotesDevice) { notesFading = true; notesLeave.restart() }
      else heldNotes = []
    }
  }
  onDeviceChanged: {
    if (notifications.length === 0 && (device ? String(device.id) : "") !== heldNotesDevice) {
      notesLeave.stop(); notesClose.stop()
      heldNotes = []; notesFading = false; notesClosing = false
    }
  }
  Timer {
    id: notesLeave
    interval: Model.MOTION.outMs * root.motion
    onTriggered: {
      // Nothing else in the section: it folds closed before it goes.
      if (!root.sectionNotes.notifications) { root.notesClosing = true; notesClose.restart() }
      else { root.heldNotes = []; root.notesFading = false }
    }
  }
  Timer {
    id: notesClose
    interval: Model.MOTION.inMs * root.motion
    onTriggered: { root.heldNotes = []; root.notesFading = false; root.notesClosing = false }
  }
  // Dismiss all (#194): offered while any can be dismissed, waiting while
  // any dismiss is still on its way to the device.
  readonly property var dismissableNotes: notifications.filter(function(n) { return n.dismissable === true })
  readonly property bool dismissingAll: !!phone && dismissableNotes.some(function(n) { return phone.isBusy("dismiss:" + n.id) })
  // Shift+Delete, as the header's button, from the Notifications section
  // only: not while editing, and (the key catcher's `blocked`) never in a field.
  readonly property bool dismissAllKeyReady: opened && mainView && !editing && cursorActive && focusSection === "notifications"
    && !isCollapsed("notifications") && !!phone && !dismissingAll && dismissableNotes.length > 0
  readonly property var can: device && device.can ? device.can : ({})

  // Layout settings, from this widget's shell.json entry. Written only by the
  // settings page (persistSettings), read everywhere else.
  // The viewed device's profile (Service.profile): its sections, their
  // order and its shortcuts, its own changes over the defaults.
  readonly property var profile: phone ? phone.profile : Model.resolveProfile(Model.readSettings(settings), null, true)
  readonly property bool showShortcuts: profile.showShortcuts
  readonly property bool showMedia: profile.showMedia
  readonly property bool showNotifications: profile.showNotifications
  readonly property bool showPhotos: profile.showPhotos
  readonly property bool showApps: profile.showApps
  readonly property bool showReceived: profile.showReceived
  // Files: the device's newest photos (#65) and the files it sent (#37).
  // The photos drawn: the device's, except when they go to none. Then the
  // tiles fade, the section folds closed, and only then are they gone (no
  // blink, no jump, no empty section left open).
  readonly property var livePhotos: phone ? phone.photos : []
  property var shownPhotos: []
  property bool photosFading: false
  property bool photosClosing: false
  onLivePhotosChanged: {
    if (livePhotos.length > 0) {
      photoLeave.stop(); photoClose.stop()
      photosFading = false; photosClosing = false
      // The same photos keep their tiles: a read starting or ending gives a
      // new list, and new tiles would restart a tile's ring and reload its
      // picture (a blink).
      if (Model.photosKey(livePhotos) !== Model.photosKey(shownPhotos)) shownPhotos = livePhotos
    } else if (shownPhotos.length > 0 && !photosFading) {
      photosFading = true
      photoLeave.restart()
    }
  }
  Timer {
    id: photoLeave
    interval: Model.MOTION.outMs * root.motion
    onTriggered: {
      // Nothing else in the section: it folds closed before it goes.
      if (!root.photosHint) { root.photosClosing = true; photoClose.restart() }
      else { root.shownPhotos = []; root.photosFading = false }
    }
  }
  Timer {
    id: photoClose
    interval: Model.MOTION.inMs * root.motion
    onTriggered: { root.shownPhotos = []; root.photosFading = false; root.photosClosing = false }
  }
  readonly property var photos: shownPhotos
  // The tiles, one per photo, changed in place (Model.listOps) so they glide.
  ListModel { id: photoModel }
  onShownPhotosChanged: {
    var keys = shownPhotos.map(Model.photoIdentity), old = []
    for (var i = 0; i < photoModel.count; i++) old.push(photoModel.get(i).key)
    Model.listOps(old, keys).forEach(function(o) {
      if (o.op === "remove") photoModel.remove(o.at, 1)
      else if (o.op === "move") photoModel.move(o.from, o.to, 1)
      else photoModel.insert(o.at, { key: o.key, json: JSON.stringify(shownPhotos[o.at]) })
    })
    for (var j = 0; j < shownPhotos.length; j++) {
      var json = JSON.stringify(shownPhotos[j])
      if (photoModel.get(j).json !== json) photoModel.setProperty(j, "json", json)
    }
  }
  readonly property var photoInfo: phone ? phone.photoInfo : null
  readonly property var received: phone ? phone.received : []
  // Something to show, or a step that makes photos possible (sshfs, the
  // phone's storage permission).
  // A refusal for want of the storage permission is not shown ahead: Gallery
  // asks for it where it is turned on (its switch grants it).
  readonly property bool photosHint: !!photoInfo && photoInfo.ok === false && !(photoInfo.missing !== "sshfs" && photoInfo.dead !== true && Model.permissionDenied(photoInfo.error))
  readonly property bool hasPhotos: photos.length > 0 || photosHint
  // The gallery could not read the device (a problem: the card at the top
  // has its Fix); anything else here is an ask, with its click in the section.
  readonly property bool photosError: photosHint && photoInfo.missing !== "sshfs"
    && (photoInfo.dead === true || !!photoInfo.error)
  // The keyboard cursor in Files: the photos (a grid of four), then the
  // received files.
  property int photoIndex: 0
  property int receivedIndex: 0
  readonly property int photoColumns: 4
  // Opening a place (an album, a file's folder, KDE Connect) closes the
  // panel: the user goes on in that window. Opening an item (a photo, a
  // received file) keeps it open, to open the next one.
  function openPhotoFolder(path) {
    if (phone && phone.demo) { phone.report("Demo: made-up photos", false); return }
    if (phone) { phone.openPath(path); root.close() }
  }
  function openPhoto(photo) {
    if (!photo) return
    if (photo.demo) { if (phone) phone.report("Demo: a made-up photo", false); return }
    if (phone) phone.openFromDevice(photo.path)
  }
  function openReceived(entry) {
    if (!entry) return
    if (String(entry.path).indexOf("/demo/") === 0) { if (phone) phone.report("Demo: a made-up file", false); return }
    if (phone) phone.openPath(entry.path, true)
  }
  function showReceivedFolder(entry) {
    if (!entry) return
    if (String(entry.path).indexOf("/demo/") === 0) { if (phone) phone.report("Demo: a made-up file", false); return }
    if (phone) { phone.revealPath(entry.path); root.close() }
  }
  readonly property var shortcutOrder: profile.shortcuts
  // What the bar pill shows beside the glyph (Bar settings; BarWidget draws it).
  readonly property var barIndicators: Model.normalizeBarIndicators(setting("barIndicators", null))
  readonly property bool batteryLowOnly: Model.layoutFlag(setting("batteryLowOnly", true))
  // The order of the sections under the header (Layout settings).
  readonly property var sectionOrder: profile.sectionOrder
  // Several devices: tabs in the header (Service.panelDevices).
  readonly property var tabDevices: phone ? phone.panelDevices : []
  readonly property bool manyDevices: tabDevices.length > 1

  property bool settingsOpen: false
  // Text messages: a two-pane view in place of the phone view, in a wider panel.
  property bool messagesOpen: false
  // Contacts: the device's cards, two panes like messages (the people, then
  // the one open), in the same wider panel.
  property bool contactsOpen: false
  // All apps: the device's apps, each opening in a window here (#116).
  property bool appsOpen: false
  readonly property bool mainView: !settingsOpen && !messagesOpen && !contactsOpen && !appsOpen

  // What the page area shows. It trails settingsOpen/messagesOpen by half a
  // transition, so the old page can leave before the new one arrives, and the
  // panel resizes (messages is wider) while nothing is on screen: the panel
  // container only fades, and resizing its surface every frame would stutter.
  property bool showSettings: false
  property bool showMessages: false
  property bool showContacts: false
  property bool showAppsPage: false
  readonly property bool showMain: !showSettings && !showMessages && !showContacts && !showAppsPage
  // Each page of Settings (the list, This computer, Add a device, a
  // device's page) is a page of its own, so moving between them animates too: the
  // scope opened is the target (targetScope), and the one shown
  // (settingsScope) changes with the page, at the change's midpoint.
  readonly property string targetPage: messagesOpen ? "messages" : contactsOpen ? "contacts" : appsOpen ? "apps" : (settingsOpen ? "settings/" + targetScope : "main")
  readonly property string shownPage: showMessages ? "messages" : showContacts ? "contacts" : showAppsPage ? "apps" : (showSettings ? "settings/" + settingsScope : "main")
  // The way of a lateral move between peers: from one device's page to
  // another's (the tabs), the way the tabs go. Every other move takes its
  // direction from the navigation stack (navSettle).
  function directionTo(target) {
    var from = shownPage.indexOf("settings/") === 0 ? shownPage.slice(9) : "", to = target.indexOf("settings/") === 0 ? target.slice(9) : ""
    var ids = tabDevices.map(function(d) { return String(d.id) })
    if (ids.indexOf(from) >= 0 && ids.indexOf(to) >= 0) return ids.indexOf(to) >= ids.indexOf(from) ? 1 : -1
    return 1
  }
  // +1 moves forward (the new page comes in from the right), -1 goes back.
  property int pageDirection: 1
  // Stretches every transition; 1 normally. The `slowMotion` IPC sets it, so
  // a transition can be caught mid-way in a screenshot.
  property real motion: 1
  // The panel's window is up (open, or fading out): what loops runs only
  // then, since a closed panel's items keep `visible`.
  readonly property bool onScreen: panel.visible

  function applyShownPage() {
    showSettings = settingsOpen
    showMessages = messagesOpen
    showContacts = contactsOpen
    showAppsPage = appsOpen
    settingsScope = targetScope
  }

  // Back to where the page was scrolled, once it is laid out.
  function putBackScroll() {
    var y = restoreY
    restoreY = 0
    if (y > 0) Qt.callLater(function() { if (panelFlick) panelFlick.contentY = Math.min(y, Math.max(0, panelFlick.contentHeight - panelFlick.height)) })
  }

  // Land on the target page at once, no transition (the panel opening).
  // Apply first: stopping runs onStopped, which only restarts when the
  // shown page is still behind.
  function snapPage() {
    applyShownPage()
    pageSwap.stop()
    pageHost.opacity = 1
    pageHost.slide = 0
  }

  // ---- Navigation: one stack of pages above a base (Model.navSettle) ----
  // The page flags above say which page shows; the stack says how the user got
  // there, so Back returns to where they came from and Home to the base. A
  // page change is read from the flags once they have settled, so an opener
  // that sets several in a row is one move. Only a lateral or scripted open
  // says so first (navAsk).
  property string navBase: "main"          // "main", or the first run's card
  property var nav: []                     // [{ key, y, idx }]: the pages above the base
  property var navBaseView: ({ y: 0 })     // the base page's scroll, put back by Home and Back
  property string navHint: ""              // "", "fresh" (scripted open) or "replace" (a tab)
  property real navLeaveY: 0
  property int navLeaveIdx: 0
  property bool navPending: false
  property real restoreY: 0                // the scroll to put back at the page change's midpoint
  readonly property bool homeVisible: Model.homeShown(nav)
  // The back arrow shows on every page above the base; the base has none
  // (the first run's card closes the panel with Esc).
  readonly property bool backVisible: nav.length > 0 || navBase === "main"
  readonly property string backTip: Model.navBackLabel(nav, navBase, navLabelContext())
  function navLabelContext() {
    var names = {}
    pairedDevices.forEach(function(d) { names[String(d.id)] = Model.deviceLabel(d) })
    return { single: pairedDevices.length === 1, names: names, mainName: manyDevices && device ? Model.deviceLabel(device) : "" }
  }
  // A page whose feature or device is gone is skipped on the way back.
  function navKeyValid(key) {
    if (key === "messages") return !device || hasTexts(device)
    if (key === "contacts") return !device || hasCards(device)
    if (key === "apps") return !!device && appsSetUp(String(device.id))
    if (key === "settings/root") return pairedDevices.length !== 1
    if (key.indexOf("settings/") !== 0) return true
    var scope = key.slice(9)
    if (["defaults", "connection", "addDevice", "ready"].indexOf(scope) >= 0) return true
    return isPaired(scope.indexOf("screen:") === 0 ? scope.slice(7) : scope.indexOf("reach:") === 0 ? scope.slice(6) : scope)
  }
  function navAsk(hint, open) {
    navHint = hint
    open()
    Qt.callLater(navForgetHint)
  }
  function navForgetHint() { navHint = "" }
  function navPruneBelow() {
    if (nav.length < 2) return
    var top = nav[nav.length - 1]
    var kept = Model.navPrune(nav.slice(0, -1), navKeyValid)
    if (kept.length !== nav.length - 1) nav = kept.concat([top])
  }
  function navSettle() {
    navPending = false
    var hint = navHint
    navHint = ""
    var target = targetPage
    if (Model.navTopKey(nav, navBase) !== target) {
      // The page left keeps what to put back: its scroll and row.
      if (nav.length > 0) nav = nav.slice(0, -1).concat([Object.assign({}, nav[nav.length - 1], { y: navLeaveY, idx: navLeaveIdx })])
      else navBaseView = { y: navLeaveY, idx: navLeaveIdx }
    }
    var r = Model.navSettle({ base: navBase, stack: nav }, target, hint)
    navBase = r.base
    nav = r.stack
    navPruneBelow()
    var top = nav.length > 0 ? nav[nav.length - 1] : navBaseView
    restoreY = r.dir < 0 && top && top.y > 0 ? top.y : 0
    if (previewLeaving) return
    if (target === shownPage && !pageSwap.running) return
    // Closed, or just opening: nothing to show off, the panel fades in anyway.
    if (!opened) { snapPage(); return }
    pageDirection = r.dir !== 0 ? r.dir : directionTo(target)
    pageSwap.restart()
  }
  onTargetPageChanged: {
    if (navPending) return
    // Taken now, before the opener scrolls to the top.
    navPending = true
    navLeaveY = panelFlick ? panelFlick.contentY : 0
    navLeaveIdx = settingsIndex
    Qt.callLater(navSettle)
  }

  // Back one page: the page below on the stack. False on the base.
  function navBack() {
    if (nav.length === 0) return false
    var to = Model.navPop(nav, navKeyValid).stack
    navShow(Model.navTopKey(to, navBase), to.length > 0 ? to[to.length - 1] : navBaseView)
    return true
  }
  // Home: the base, in one move.
  function goHome() {
    if (!Model.homeShown(nav)) return
    navShow(navBase, navBaseView)
  }
  // Show a page that is on the stack already: its view is put back, not
  // opened afresh.
  function navShow(key, view) {
    var p = Model.navPlace(key)
    editing = false
    replyingTo = ""
    replyFocused = false
    composing = false
    composerFocused = false
    settingsOpen = p.settingsOpen
    messagesOpen = p.messagesOpen
    contactsOpen = p.contactsOpen
    appsOpen = p.appsOpen
    if (p.settingsOpen) {
      iconPicking = false
      if (p.scope === "root") readAllFeatures()
      else readScopeDevice(p.scope)
      targetScope = p.scope
      settingsIndex = view && view.idx > 0 ? view.idx : 0
    } else if (p.messagesOpen) {
      if (sms) sms.start()
    } else if (p.contactsOpen) {
      if (contacts) contacts.opened()
    } else if (p.appsOpen) {
      if (device) readAppsFor(String(device.id))
    }
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }
  // Esc and the back arrow: back a page; on the base, the panel closes.
  function backOrClose() { if (!navBack()) close() }

  // The card (the panel's box) follows the page's size with an animation.
  // KeyboardPanel is a full-screen layer surface and the card an item inside
  // it, so this costs no window resize. Snapping it at the swap was the jump
  // seen mid-transition on the way to and from messages (the width) and back
  // from settings (the height). Only page changes animate it: a fold already
  // animates the height itself, and a second animation on top would lag.
  // The page's width, plus its margins on both sides (pageGutter).
  // Messages and Contacts are the same two panes in the same box, so going
  // from one to the other moves the pages and leaves the card where it is.
  readonly property real targetCardWidth: screenOpeningRect ? screenOpeningRect.w
    : panel.fittedContentWidth((showMessages || showContacts ? Style.space(880) : showAppsPage ? Style.space(640) : Style.space(400)) + 2 * pageGutter)
  // The margin every page keeps on both sides, wide enough for the scroll
  // bar (about 7 px, drawn at the right edge) and a gap: when the bar shows,
  // nothing is under it, and nothing shifts when it comes or goes.
  readonly property real pageGutter: Style.space(12)
  // No cap of our own: KeyboardPanel already clamps to what fits on screen.
  readonly property real targetCardHeight: screenOpeningRect ? screenOpeningRect.h : panel.fittedContentHeight(column.implicitHeight)
  property real cardWidth: targetCardWidth
  property real cardHeight: targetCardHeight
  Behavior on cardWidth {
    enabled: pageSwap.running || deviceSwap.running || previewSwap.running || root.cardMorphing
    NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
  }
  Behavior on cardHeight {
    enabled: pageSwap.running || deviceSwap.running || previewSwap.running || root.cardMorphing
    NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
  }

  SequentialAnimation {
    id: pageSwap
    readonly property real travel: Style.space(28)
    ParallelAnimation {
      NumberAnimation { target: pageHost; property: "opacity"; to: 0; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.InCubic }
      NumberAnimation { target: pageHost; property: "slide"; to: -root.pageDirection * pageSwap.travel; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.InCubic }
    }
    ScriptAction {
      script: {
        root.applyShownPage()
        pageHost.slide = root.pageDirection * pageSwap.travel
        if (panelFlick) panelFlick.contentY = 0
        root.putBackScroll()
      }
    }
    ParallelAnimation {
      NumberAnimation { target: pageHost; property: "opacity"; to: 1; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
      NumberAnimation { target: pageHost; property: "slide"; to: 0; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
    }
    // A change of mind mid-way (Esc right after opening) lands too.
    onStopped: if (root.shownPage !== root.targetPage) pageSwap.restart()
  }

  // Leaving the preview (backToSetup): the still of the old page fades and
  // slides out, the real page and the panel's size take over at the
  // midpoint, and the page comes in: the same beat as pageSwap.
  SequentialAnimation {
    id: previewSwap
    ParallelAnimation {
      NumberAnimation { target: previewStripCard; property: "opacity"; from: 1; to: 0; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.InCubic }
      NumberAnimation { target: pageStill; property: "opacity"; from: 1; to: 0; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.InCubic }
      NumberAnimation { target: pageStill; property: "x"; from: 0; to: pageSwap.travel; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.InCubic }
    }
    ScriptAction {
      script: {
        pageStill.visible = false
        pageStill.source = ""
        pageStill.x = 0
        pageStill.opacity = 1
        previewStrip.held = false
        root.applyShownPage()
        root.cardWidth = Qt.binding(function() { return root.targetCardWidth })
        root.cardHeight = Qt.binding(function() { return root.targetCardHeight })
        pageColumn.opacity = 1
        pageHost.opacity = 0
        pageHost.slide = -pageSwap.travel
        if (panelFlick) panelFlick.contentY = 0
      }
    }
    ParallelAnimation {
      NumberAnimation { target: pageHost; property: "opacity"; to: 1; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
      NumberAnimation { target: pageHost; property: "slide"; to: 0; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
    }
    onStopped: {
      root.previewLeaving = false
      previewStrip.held = false
      previewStripCard.opacity = 1
      pageStill.visible = false
      pageStill.source = ""
      pageColumn.opacity = 1
      pageHost.opacity = 1
      pageHost.slide = 0
      root.applyShownPage()
      root.cardWidth = Qt.binding(function() { return root.targetCardWidth })
      root.cardHeight = Qt.binding(function() { return root.targetCardHeight })
    }
  }

  // The same beat for changing the viewed device (switchDevice).
  SequentialAnimation {
    id: deviceSwap
    ParallelAnimation {
      NumberAnimation { target: pageHost; property: "opacity"; to: 0; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.InCubic }
      NumberAnimation { target: pageHost; property: "slide"; to: -root.deviceDirection * pageSwap.travel; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.InCubic }
    }
    ScriptAction {
      script: {
        root.applyDevice()
        pageHost.slide = root.deviceDirection * pageSwap.travel
        if (panelFlick) panelFlick.contentY = 0
      }
    }
    ParallelAnimation {
      NumberAnimation { target: pageHost; property: "opacity"; to: 1; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
      NumberAnimation { target: pageHost; property: "slide"; to: 0; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
    }
    // Stopped mid-way (the panel closing): land where it was going.
    onStopped: { if (root.pendingDevice !== "") root.applyDevice(); pageHost.opacity = 1; pageHost.slide = 0 }
  }
  readonly property var sms: phone ? phone.sms : null
  // The viewed device's contacts (Service.contacts): it follows the device
  // by itself, and reads its cards when the page opens on it.
  readonly property var contacts: phone ? phone.contacts : null

  // What a click came to ("Clipboard sent", or why it failed), shown as a
  // toast over the panel: it never pushes the content down.
  readonly property string toastText: phone && phone.actionStatus !== "" ? phone.actionStatus
    : (sms && sms.lastError !== "" ? sms.lastError : "")
  readonly property bool toastFailed: phone && phone.actionStatus !== "" ? phone.actionFailed : (sms && sms.lastError !== "")

  // The setup checks run while a panel shows them: nothing connected, or
  // the settings page open.
  // Always while open: the gear's dot says when a check on this computer fails.
  readonly property bool wantsSetup: opened
  property bool countedSetup: false
  onWantsSetupChanged: {
    if (!phone || wantsSetup === countedSetup) return
    phone.setupWanted = Math.max(0, phone.setupWanted + (wantsSetup ? 1 : -1))
    countedSetup = wantsSetup
  }

  // The service sends results to Omarchy's on-screen display while no panel
  // is open (the file chooser closes it, for one).
  onOpenedChanged: {
    // The screen opening outlives the panel's fade (the card stays the
    // waiting window while it fades over the real one); opened again, the
    // card is the page from the start.
    if (opened) { openingGone.stop(); screenOpening = null; cardMorphing = false }
    else {
      screenWaitOpen = ""   // closed: no longer waiting to open the screen
      soundTarget = null    // the sound card goes with the panel
      keysOpen = false      // so does the Keys overlay
      fixAsk = null         // so does the ask to fix what stopped
      // A password card not answered goes with the last panel: nothing
      // runs (another monitor's panel may still show it).
      if (phone && phone.rootAsk && phone.openPanels <= 1) phone.cancelRoot()
      if (screenOpening) openingGone.restart()
      // A field that held the keyboard at close must not hold it at the next open.
      keyCatcher.forceActiveFocus()
    }
    if (phone) phone.openPanels = Math.max(0, phone.openPanels + (opened ? 1 : -1))
    settled = false
    if (opened) settleTimer.restart()
    // Where it was, for a reopen within Model.KEEP_PLACE_MS (onOpened): the
    // page the user chose, not a detour the panel took by itself (screenDetour).
    else if (screenDetour && screenId === screenDetour.id && settingsOpen && nav.length > 0) {
      // The page below the detour is the place kept, with the stack under it.
      var kept = nav.slice(0, -1)
      var below = kept.length > 0 ? kept[kept.length - 1] : navBaseView
      leftPlace = Object.assign({ at: Date.now(), device: device ? String(device.id) : "", y: below.y || 0, nav: kept },
                                Model.navPlace(Model.navTopKey(kept, navBase)))
    }
    else leftPlace = { at: Date.now(), settingsOpen: settingsOpen, messagesOpen: messagesOpen, contactsOpen: contactsOpen, appsOpen: appsOpen, scope: targetScope,
                       device: device ? String(device.id) : "", y: panelFlick ? panelFlick.contentY : 0, nav: nav }
    if (!opened) screenDetour = null
  }
  property var leftPlace: null
  // The panel went to a screen's setup page by itself (the user pressed
  // Screen and it could not open yet): the page below it is the place kept
  // when the panel closes there. Gone once the user leaves it.
  property var screenDetour: null
  // The page's keyboard cursor, drawn once (CursorGlide, in pageHost).
  property Item cursorGlide: null
  // A hover moves the cursor only when the pointer moved (PointerGate).
  function hoverTake(action) { pointerGate.take(action) }
  function hoverMovedTo(p) { return pointerGate.movedTo(p) }

  // Size animations (folds, the carousel, the cover) run for the user's own
  // changes only. A hidden page has no height, so while a page appears (or
  // the panel opens) every section would otherwise grow from nothing: that
  // made the way back from settings and messages stutter.
  property bool settled: false
  Timer {
    id: settleTimer
    interval: Model.MOTION.inMs * root.motion + 40
    onTriggered: root.settled = root.opened && !pageSwap.running && !deviceSwap.running
  }
  Connections {
    target: pageSwap
    function onRunningChanged() {
      root.settled = false
      if (!pageSwap.running) settleTimer.restart()
    }
  }
  Connections {
    target: deviceSwap
    function onRunningChanged() {
      root.settled = false
      if (!deviceSwap.running) settleTimer.restart()
    }
  }
  Component.onDestruction: {
    if (opened && phone) phone.openPanels = Math.max(0, phone.openPanels - 1)
    if (countedSetup && phone) phone.setupWanted = Math.max(0, phone.setupWanted - 1)
  }
  property int settingsIndex: 0

  // ---- Settings for devices ----
  // What the settings page is: "root" (several devices: the status, My
  // devices, For all devices), "defaults" (For all devices), "connection"
  // (diagnostics: this computer's checks, reached from a problem),
  // "ready" (the first run), "addDevice", "screen:<id>", or a device's id
  // (its page; with one device, Settings' first page).
  property string settingsScope: "root"
  property string targetScope: "root"
  readonly property var pairedDevices: phone ? phone.ordered : []
  readonly property bool singleDevice: pairedDevices.length <= 1
  readonly property var scopeDevice: {
    for (var i = 0; i < pairedDevices.length; i++) if (String(pairedDevices[i].id) === settingsScope) return pairedDevices[i]
    return null
  }
  readonly property int scopeIndex: {
    for (var i = 0; i < pairedDevices.length; i++) if (scopeDevice && pairedDevices[i].id === scopeDevice.id) return i
    return -1
  }
  readonly property bool editingDevice: !!scopeDevice
  readonly property var profilesRead: phone ? phone.profiles : Model.readSettings(settings)
  readonly property var scopeProfile: scopeDevice ? Model.resolveProfile(profilesRead, scopeDevice, scopeIndex === 0) : null
  // The profile the page's groups edit: the device's own on its page, else
  // the defaults (with one device, the flat keys as always).
  readonly property var editProfile: editingDevice ? scopeProfile : Model.resolveProfile(profilesRead, null, true)
  // Screen and apps: a page for one device ("screen:<id>"), set up through
  // scrcpy and adb (Model.screenSetup); reached from the Screen shortcut
  // and from the device's page.
  readonly property string screenId: settingsScope.indexOf("screen:") === 0 ? settingsScope.slice(7) : ""
  readonly property var screenDevice: {
    var list = snapshot && snapshot.devices ? snapshot.devices : []
    for (var i = 0; i < list.length; i++) if (String(list[i].id) === screenId) return list[i]
    return null
  }
  readonly property var screenPairing: phone && phone.screenPairing && phone.screenPairing.device === screenId ? phone.screenPairing : null
  // From anywhere: a page for one device ("reach:<id>", #119), its mesh
  // address and an address typed for it (Model.reachSetup); reached from
  // its feature's row.
  readonly property string reachId: settingsScope.indexOf("reach:") === 0 ? settingsScope.slice(6) : ""
  readonly property var reachDevice: {
    var list = snapshot && snapshot.devices ? snapshot.devices : []
    for (var i = 0; i < list.length; i++) if (String(list[i].id) === reachId) return list[i]
    return null
  }
  readonly property var reachSetup: reachId === "" ? null
    : Model.reachSetup(phone ? phone.featureReports[reachId] || null : null, reachDevice, setupChecks,
                       (featureRowsById[reachId] || []).filter(function(r) { return r.key === "reach" })[0] || null,
                       phone ? phone.screenOf(reachId) : null)
  // The address field has focus (typing goes to it, not to the keys).
  property bool reachFieldFocused: false
  readonly property var screenSetup: screenId === "" ? null
    : Model.screenSetup(phone ? phone.screenOf(screenId) : null, screenDevice, screenPairing, screenDockedFor(screenId), screenFitFor(screenId),
                        screenWaitOpen !== "" && screenWaitOpen === screenId, appSoundFor(screenId), screenStretchFor(screenId))
  // The user pressed Screen while the device could not be reached (off after
  // a restart, away): its page says what to do, and the screen opens by
  // itself the moment it can, with no second click. Leaving the page or
  // closing the panel lets it go.
  property string screenWaitOpen: ""
  property var screenWaitApp: null
  // Opens under the bar (docked) or as a window, for a device: its profile (with one device,
  // the flat keys).
  // Screen and apps turned on for the device (its switch on its page).
  function screenOnFor(id) {
    for (var i = 0; i < pairedDevices.length; i++)
      if (String(pairedDevices[i].id) === String(id)) return Model.resolveProfile(profilesRead, pairedDevices[i], i === 0).screenFeature !== false
    return true
  }
  // Off: its window closes; on again: as it was set up.
  function setScreenFeature(id, on) {
    if (singleDevice) persistSettings({ screenFeature: on ? undefined : false })
    else persistDeviceProfile(String(id), { screenFeature: on ? null : false })
    if (!on && phone && phone.screenIsOpen(String(id))) phone.closeScreen(String(id))
    if (on && phone) phone.readScreen(String(id))
  }
  // Calls here (Bluetooth, #59) turned on for the device: its switch on its
  // page. Off, its calls are followed by KDE Connect alone.
  function callsHereFor(id) {
    for (var i = 0; i < pairedDevices.length; i++)
      if (String(pairedDevices[i].id) === String(id)) return Model.resolveProfile(profilesRead, pairedDevices[i], i === 0).callsHere !== false
    return true
  }
  function setCallsHere(id, on) {
    if (singleDevice) persistSettings({ callsHere: on ? undefined : false })
    else persistDeviceProfile(String(id), { callsHere: on ? null : false })
  }
  // The Bluetooth phones other devices are already matched to.
  function bluetoothMatched(id) {
    return pairedDevices.filter(function(d) { return String(d.id) !== String(id) && d.handsfree && d.handsfree.address })
      .map(function(d) { return d.handsfree.address })
  }
  function screenDockedFor(id) {
    for (var i = 0; i < pairedDevices.length; i++)
      if (String(pairedDevices[i].id) === String(id)) return Model.resolveProfile(profilesRead, pairedDevices[i], i === 0).screenDocked
    return true
  }
  // Experimental: a tiled screen's tile takes the device's width.
  function screenFitFor(id) {
    for (var i = 0; i < pairedDevices.length; i++)
      if (String(pairedDevices[i].id) === String(id)) return Model.resolveProfile(profilesRead, pairedDevices[i], i === 0).screenFitTile
    return false
  }
  function toggleScreenFit(id) {
    var next = !screenFitFor(id)
    if (singleDevice) persistSettings({ screenFitTile: next })
    else persistDeviceProfile(String(id), { screenFitTile: next })
  }
  function screenStretchFor(id) {
    for (var i = 0; i < pairedDevices.length; i++)
      if (String(pairedDevices[i].id) === String(id)) return Model.resolveProfile(profilesRead, pairedDevices[i], i === 0).screenStretch
    return false
  }
  // Kept, and its window (if open) opened again in its place with it.
  function toggleScreenStretch(id) {
    var next = !screenStretchFor(id)
    if (singleDevice) persistSettings({ screenStretch: next })
    else persistDeviceProfile(String(id), { screenStretch: next })
    phone.setScreenStretch(String(id), next)
  }
  function setAppSound(id, sound) {
    if (appSoundFor(id) === sound) return
    if (singleDevice) persistSettings({ appSound: sound })
    else persistDeviceProfile(String(id), { appSound: sound })
  }
  function toggleScreenDocked(id) {
    var next = !screenDockedFor(id)
    if (singleDevice) persistSettings({ screenDocked: next })
    else persistDeviceProfile(String(id), { screenDocked: next })
    if (phone) phone.dockScreen(id, next, { rect: dockRectFor(id), ctx: dockCtx() })
  }
  // The screen link reaches the device now (adb), whatever KDE Connect says.
  function screenReaches(id) {
    var st = phone ? phone.screenOf(String(id)) : null
    return !!st && st.state === "ready" && screenOnFor(id)
  }
  // Here by one gateway or another: KDE Connect, or the screen link alone
  // (its screen and apps work; what KDE Connect carries waits for it).
  readonly property bool screenHere: !!device && !reachable && screenReaches(device.id)
  // Calls reach it over Bluetooth hands-free while KDE Connect is away.
  function callsReach(id) { return !!phone && phone.callsReady(String(id)) }
  readonly property bool callsHere: !!device && !reachable && callsReach(device.id)
  readonly property bool deviceHere: reachable || screenHere || callsHere
  // What reaches each device KDE Connect does not (Model.hereOnlyLine).
  readonly property var hereOnlyLines: {
    var out = {}
    pairedDevices.forEach(function(d) {
      if (d.reachable === true) return
      var line = Model.hereOnlyLine(screenReaches(d.id), callsReach(d.id))
      if (line !== "") out[String(d.id)] = line
    })
    return out
  }
  readonly property bool screenInstalled: setupChecks.some(function(c) { return c.key === "screen" && c.ok })
  function openScreenSetup(id) {
    if (!id) return
    if (!settingsOpen) openSettings()
    openScope("screen:" + id)
    if (phone) phone.readScreen(id)
  }
  // Screen and apps is on for the viewed device: its options page (where it
  // opens, its sound) is one step away, whatever the page the user is on.
  function screenOptionsFor(d) {
    if (!d) return false
    var row = (featureRowsById[String(d.id)] || []).filter(function(r) { return r.key === "screen" })[0]
    return !!row && row.on !== false && row.state !== "unavailable"
  }
  // Settings' feature row (its index): the page of that row's device.
  function openScreenOptionsRow(index) {
    var row = settingsRows[index]
    var d = featureDevice()
    if (row && d && row.opens === "screen") openScreenSetup(String(d.id))
  }
  // The key o on the Screen shortcut or in the Apps section.
  function screenOptionsKey() {
    var onScreen = focusSection === "actions" && (actions[actionIndex] || {}).key === "screen"
    if (!onScreen && focusSection !== "apps") return false
    if (!screenOptionsFor(device)) return false
    openScreenOptions()
    return true
  }
  function openScreenOptions() {
    if (device && screenOptionsFor(device)) openScreenSetup(String(device.id))
  }
  // A This computer row's button: its fix (a card first when it needs a
  // password).
  function fixRequested(what) { if (phone) phone.fixSetup(what) }
  // Wireless debugging seen on the device while its page shows: the code
  // shows by itself, once per visit (Stop, or a failure, leaves it to the
  // button). Showing a code pairs nothing until the device scans it.
  property string screenAutoPaired: ""
  onScreenSetupChanged: {
    var s = screenSetup
    // Waiting to open (screenWaitOpen) and now it can: it opens.
    if (s && screenWaitOpen !== "" && screenWaitOpen === screenId && s.state === "ready") {
      screenWaitOpen = ""
      // An app pressed while the device could not be reached opens now
      // instead of the screen.
      var app = screenWaitApp
      screenWaitApp = null
      if (app && phone) phone.pressApp(screenId, app, appSoundFor(screenId))
      else screenAction("open")
      return
    }
    if (!s || !phone || !opened || !showSettings || screenPairing || screenAutoPaired === screenId) return
    var st = phone.screenOf(screenId)
    if (st && st.seen === true && (s.state === "pair" || s.state === "off")) {
      screenAutoPaired = screenId
      phone.startScreenPair(screenId)
    }
  }
  // ---- The screen opening, docked: the card becomes the window ----
  // On Screen, the card grows into the docked window's rectangle (the
  // device's display fitted under the chip, Model.dockRect) and waits there
  // (Connecting…); the window opens at exactly that place under it, with no
  // animation of its own, then the panel fades out over it. Tiled, the tile
  // waits instead. A failure grows the card back to the page.
  property var screenOpening: null        // { id, name, tip } while it opens
  // Which tip the next opening shows: in memory, from the day, so a restart
  // does not start over at the first.
  property int screenTipNext: Math.floor(Date.now() / 86400000)
  property bool cardMorphing: false       // the card's size follows at MOTION
  // The chip's place, as KeyboardPanel places a card: the bridge keeps a
  // docked window there when the device turns or unfolds.
  function dockCtx() {
    var a = panel.anchorScreenPos
    return { barPos: panel.barPos, screenW: panel.screenW, screenH: panel.screenH,
      barW: panel.barW, barH: panel.barH, gap: panel.gap, margin: panel.margin,
      anchorX: a.x, anchorY: a.y, anchorW: panel.anchorW, anchorH: panel.anchorH }
  }
  function dockRectFor(id) {
    return Model.dockRect(Object.assign({ display: phone ? phone.screenDisplay(String(id)) : null }, dockCtx()))
  }
  readonly property var screenOpeningRect: screenOpening ? dockRectFor(screenOpening.id) : null
  function startScreenOpening(d) {
    if (!phone || !d || screenOpening) return
    // Its docked window is open already (wherever the user put it): brought
    // forward, no card journey to a place it may not be.
    if (phone.screenWatchers[String(d.id)]) {
      close()
      Qt.callLater(function() { root.phone.focusScreen(String(d.id)) })
      return
    }
    cardMorphing = true
    morphSettle.stop()
    var known = phone.screenOf(String(d.id))
    screenOpening = { id: String(d.id), name: Model.deviceLabel(d), tip: Model.screenTip(screenTipNext, known ? known.keys : null), since: Date.now() }
    screenTipNext++
    phone.pressScreen(String(d.id), true, function() { return { rect: root.screenOpeningRect, ctx: root.dockCtx() } }, false, screenStretchFor(String(d.id)))
  }
  function endScreenOpening() {
    if (!screenOpening) return
    screenOpening = null
    morphSettle.restart()
  }
  // A demo turn: the watcher's "revealed", as a new picture would bring it.
  Timer { id: demoReveal; interval: 450; onTriggered: if (root.phone) root.phone.screenRevealed("demo") }
  // The screen is open under the card: the panel fades out over it, and the
  // keyboard goes to it.
  function handOffScreen(id) {
    if (!opened) return
    close()
    if (phone) Qt.callLater(function() { root.phone.focusScreen(id) })
  }
  Timer { id: handOff; property string device: ""; onTriggered: root.handOffScreen(device) }
  // KeyboardPanel fades out in 140 ms: the opening ends after that.
  Timer {
    id: openingGone
    interval: 220
    onTriggered: if (!root.opened) { root.screenOpening = null; root.cardMorphing = false }
  }
  // The card's size animates while the shape changes, and for one beat
  // after it goes back.
  Timer {
    id: morphSettle
    interval: Model.MOTION.inMs * root.motion + 40
    onTriggered: if (!root.screenOpening) root.cardMorphing = false
  }
  function screenAction(key) {
    if (!phone || screenId === "") return
    if (key === "install") phone.fixSetup("screen")
    else if (key === "pair") phone.startScreenPair(screenId)
    else if (key === "stopPair") phone.stopScreenPair()
    else if (key === "check") phone.readScreen(screenId)
    else if (key === "wireless") phone.runSteps(screenId, [Model.wirelessStep(Model.deviceLabel(screenDevice))], "screen:wireless")
    else if (key === "open" && phone.screenIsOpen(screenId)) {
      // Open: brought forward with the keyboard, as the shortcut does.
      close()
      Qt.callLater(function() { root.phone.focusScreen(root.screenId) })
    }
    else if (key === "open") {
      if (screenDockedFor(screenId) && screenDevice) startScreenOpening(screenDevice)
      else phone.pressScreen(screenId, false, null, screenFitFor(screenId), screenStretchFor(screenId))
    }
    else if (key === "place") toggleScreenDocked(screenId)
    else if (key === "dockOn" && !screenDockedFor(screenId)) toggleScreenDocked(screenId)
    else if (key === "dockOff" && screenDockedFor(screenId)) toggleScreenDocked(screenId)
    else if (key === "stretch") toggleScreenStretch(screenId)
    else if (key === "fitTile") toggleScreenFit(screenId)
    else if (key === "appSound") {
      // Enter: the next of the three it can offer.
      var limits = Model.soundLimits(phone.screenOf(screenId))
      var places = Model.SOUND_PLACES.filter(function(p) { return limits[p] === "" })
      setAppSound(screenId, places[(places.indexOf(appSoundFor(screenId)) + 1) % places.length])
    }
  }
  // Read again while the page shows (a setting turned on, the cable
  // plugged in, the install done); a pairing on the page stops when it goes.
  Timer {
    interval: 3000
    repeat: true
    running: root.opened && root.showSettings && root.screenId !== "" && !root.screenPairing
    onTriggered: if (root.phone) root.phone.readScreen(root.screenId)
  }
  onScreenIdChanged: {
    if (screenId === "" && phone && phone.screenPairing) phone.stopScreenPair()
    screenAutoPaired = ""
    if (screenWaitOpen !== "" && screenWaitOpen !== screenId) screenWaitOpen = ""
    if (screenDetour && screenDetour.id !== screenId) screenDetour = null   // the user went elsewhere
  }
  Connections {
    target: root.phone
    // Omarchy's Bluetooth opened for a step (pairing for calls): it takes
    // the keyboard, so the panel closes; open again, the row carries on.
    function onPlaceOpened() { if (root.opened) root.close() }
    function onScreenSetupNeeded(id, app) {
      root.endScreenOpening()
      if (!root.opened) return
      root.screenWaitApp = app || null
      // What was pressed (an app, the screen) opens as soon as it can: set
      // up the first time, or back after a restart; no second click.
      root.screenWaitOpen = String(id)
      // The page it pushes is a detour, not a place the user chose: closing
      // there keeps the page below it (onOpenedChanged).
      root.screenDetour = root.settingsOpen && root.screenId === String(id) ? null : { id: String(id) }
      root.openScreenSetup(id)
    }
    // A place opened: the panel fades out over it (docked, the window is
    // where the card was), and the keyboard goes to it.
    function onScreenOpened(id) {
      if (!root.opened) return
      // The tip stays up long enough to be read; a slower phone adds nothing.
      var o = root.screenOpening
      var wait = o && o.tip ? Model.tipReadMs(o.tip) - (Date.now() - o.since) : 0
      handOff.device = id
      if (wait > 0) { handOff.interval = wait; handOff.restart() }
      else root.handOffScreen(id)
    }
    function onScreenOpenFailed(id) { root.endScreenOpening() }
    // Set up: the Screen shortcut joins the device's shortcuts, once (the
    // user may take it away). Only an open panel writes, so one monitor's.
    function onScreenStatesChanged() {
      if (!root.opened || !root.phone) return
      for (var i = 0; i < root.pairedDevices.length; i++) {
        var d = root.pairedDevices[i]
        var st = root.phone.screenOf(String(d.id))
        if (!st || st.state !== "ready" || root.phone.demo) continue
        var changes = Model.screenShortcutChanges(root.settings, String(d.id), Model.resolveProfile(root.profilesRead, d, i === 0), root.singleDevice, i === 0)
        if (changes) root.persistSettings(changes)
      }
    }
  }
  // What the settings page binds to: never missing, even for the moment a
  // reload tears the panel down.
  readonly property var editedProfile: editProfile || ({ showShortcuts: true, showMedia: true, showNotifications: true, showPhotos: true, showReceived: true,
    shortcuts: [], sectionOrder: [], barIndicators: [], batteryLowOnly: true, custom: {} })
  // ---- This computer (settings scope "connection"), Add a device ----
  // Checks the user chose not to fix (a firewall on a Bluetooth-only
  // machine): they no longer count as problems.
  // The phone the app's QR code is for on Add a device: "android" (the
  // default; the key is left out) or "ios". Kept, so the next device added
  // starts on the same choice.
  readonly property string appPlatform: setting("appPlatform", "android") === "ios" ? "ios" : "android"
  function setAppPlatform(p) { persistSettings({ appPlatform: p === "ios" ? "ios" : undefined }) }
  readonly property var ignoredChecks: {
    var v = setting("ignoredChecks", [])
    return Model.asList(v)
  }
  readonly property var setupChecks: phone ? Model.checksHeld(phone.setupChecks, phone.daemon, phone.daemonAutoPending) : []
  readonly property int computerIssues: Model.connectionIssues(setupChecks, ignoredChecks)
  // ---- What a device can do (docs/design/setup.md, #128): its gateways,
  //      their setup items, and its features from them; one action each ----
  function screenBrief(id) {
    var st = phone ? phone.screenOf(String(id)) : null
    if (st) return { state: st.state, seen: st.seen === true, line: Model.screenSetup(st, phone.findDevice(id), null, true, false, false, "here").line }
    // This computer's checks not in yet (just started): still looking.
    return screenInstalled || setupChecks.length === 0 ? null : { state: "tools", line: "This computer is not ready" }
  }
  // Every paired device's setup (Model.deviceSetup: items, features,
  // gateways), worked out once per change, closed or open, so the first
  // frame of an opening draws from what is already there instead of
  // rebuilding everything derived from it (each panel has its own; the rest
  // read from here). Each feature row
  // carries what a fix left (pending: a step for the user, waiting or to
  // check again; or it did not work) and whether it is a problem (Fix and
  // Fix with AI show on every problem, always).
  readonly property var setupById: {
    var out = {}
    if (!phone) return out
    var pend = phone.featurePending
    pairedDevices.forEach(function(d) {
      var id = String(d.id)
      var setup = Model.deviceSetup({ report: phone.featureReports[id] || null, screen: screenBrief(id), name: Model.deviceLabel(d),
                                      checks: setupChecks, own: { screenFeature: screenOnFor(id), callsHere: callsHereFor(id) },
                                      bluetooth: snapshot ? snapshot.bluetooth || null : null, handsfree: d.handsfree || null,
                                      matched: bluetoothMatched(id), reachable: d.reachable === true || screenReaches(d.id),
                                      deviceName: String(d.name || "") })
      setup.features = setup.features.map(function(r) {
        var p = pend[id + ":" + r.key] || null
        if (p && r.state === "on") p = null   // done: nothing pending
        var asked = phone.featureAsked[id + ":" + r.key] || null
        return Object.assign({}, r, { pending: p, problem: r.state === "attention" || (!!p && p.failed),
                                      shown: asked ? asked.on : r.on !== false })
      })
      out[id] = setup
    })
    return out
  }
  readonly property var featureRowsById: {
    var out = {}
    Object.keys(setupById).forEach(function(id) { out[id] = setupById[id].features })
    return out
  }
  function featureRowsFor(d) { return d ? (featureRowsById[String(d.id)] || []) : [] }
  // Pending steps that are done go, every device's: the feature is on, or
  // the user's step it waited for is done, and then the rest runs by itself
  // (one switch gets it working).
  function resolvePendingFeatures() {
    if (!phone || !opened) return
    Object.keys(featureRowsById).forEach(function(id) {
      featureRowsById[id].forEach(function(r) {
        var p = phone.pendingFor(id, r.key)
        if (!p) return
        if (r.state === "on") { phone.setPending(id, r.key, null); return }
        // Done: no step for that item is left (or not that one step: the
        // next step of the same item may follow it).
        if (p.wait && p.waitFor && !(r.steps || []).some(function(s) { return s.item === p.waitFor && (!p.waitLabel || s.label === p.waitLabel) })) {
          phone.setPending(id, r.key, null)
          var d = phone.findDevice(id)
          if (d) Qt.callLater(function() { root.featureAction(r, d, true) })
        }
      })
    })
  }
  // Only while the panel is open: nothing carries on by itself unseen, and
  // opening resolves what changed meanwhile. Later, never inside the change:
  // it writes what setupById reads.
  onFeatureRowsByIdChanged: Qt.callLater(resolvePendingFeatures)
  // Fix with AI: what is wrong, and what the plugin's own fix did.
  function aiProblem(r) { return { label: r.label, where: viewedKind(), detail: (r.detail || (r.pending ? r.pending.text : "")) + (r.cause ? ": " + r.cause : ""), tried: r.pending ? r.pending.tried : "" } }
  function aiProblemOf(p) { return { label: p.label + (p.gateway ? " via " + p.gateway : ""), where: p.whereKind || "", detail: (p.facts || p.detail) + (p.cause ? ": " + p.cause : ""), tried: p.tried || "" } }
  function viewedKind() { return device ? Model.deviceNoun(device) : "device" }
  function fixWithAi(what, index) {
    if (!phone) return
    var list = []
    if (what === "features") list = featureRowsFor(featureDevice()).filter(function(r) { return r.problem || r.state === "setup" }).map(aiProblem)
    else if (what === "feature") list = [aiProblem(settingsRows[index])]
    else if (what === "check") { var c = settingsRows[index]; list = [{ label: c.label, where: "this computer", detail: (c.status || "") + (c.detail ? ": " + c.detail : ""), tried: "" }] }
    else if (what === "all") list = allProblems.map(aiProblemOf)
    else if (what === "gallery") list = [{ label: "Gallery", where: viewedKind(), detail: photoInfo ? (photoInfo.error || "it could not read the device") : "", tried: photoInfo && photoInfo.dead ? "it mounted the storage again once; it still did not answer" : "" }]
    if (list.length === 0) return
    phone.fixWithAi(list)
    root.close()
  }
  // What needs the user, each problem once where its cause is: this
  // computer's, then every connected device's (Model.settingsProblems).
  // Settings' status lists them; the gear's dot and the main page's line
  // count them.
  readonly property var rawProblems: Model.settingsProblems(setupChecks, ignoredChecks,
    pairedDevices.filter(function(d) { return d.reachable === true || screenReaches(d.id) }).map(function(d) {
      return { id: String(d.id), title: Model.deviceLabel(d), noun: Model.deviceNoun(d), setup: setupById[String(d.id)] || null, rows: featureRowsFor(d) }
    }))
  // A problem whose fix needs no password and no change on the device is
  // fixed by the plugin and shown only if that did not work (Model.AUTO_FIXES).
  readonly property var allProblems: Model.problemsShown(rawProblems, phone ? phone.autoFixes : null)
  // Run on a read made with a panel open, never on the report left from the last opening.
  onRawProblemsChanged: Qt.callLater(runAutoFixes)
  function runAutoFixes() { if (opened && phone) phone.autoFixProblems(rawProblems) }
  readonly property int settingsIssues: allProblems.length
  // The card at the top of the main page, closed: the problems it showed
  // then stay out of it, and a new one brings it back. The gear's dot, the
  // dots on what a problem affects and Settings' status keep every problem.
  // Kept with the settings, written on the close only.
  readonly property var closedProblems: {
    var v = setting("closedProblems", [])
    return Model.asList(v)
  }
  function problemId(p) { return Model.problemId(p) }
  // The page open, as the entries name it (Model.FEATURES `entries`).
  readonly property string pageKey: showSettings ? (screenId !== "" ? "screen" : reachId !== "" ? "reach" : "")
    : showAppsPage ? "apps" : showContacts ? "contacts" : showMessages ? "messages" : ""
  readonly property bool pageMarked: pageKey !== "" && marks.pages[pageKey] === true
  readonly property string viewedId: device ? String(device.id) : ""
  readonly property var problemCard: Model.problemCard(allProblems, closedProblems, viewedId)
  readonly property bool cardShown: !!problemCard
  // Held while it folds away, so its text does not blank.
  property var shownProblemCard: null
  onProblemCardChanged: if (problemCard) shownProblemCard = problemCard
  function closeProblemCard() { persistSettings({ closedProblems: allProblems.map(problemId) }) }
  // A dot on every way into what a problem affects (this device's), closed or not.
  readonly property var marks: Model.problemMarks(allProblems, viewedId)
  // Fix on a problem: the steps the plugin can do, then `then` (the action
  // the user asked for, when this was asked before it). A step only the user
  // can do opens where it is done (the feature's row does that).
  function problemPlan(p) {
    if (!p) return []
    if (p.where !== "computer") return Model.problemsPlan([p])
    var c = Model.connectionRows(setupChecks, ignoredChecks).filter(function(k) { return k.key === p.key })[0]
    return c && ["install", "start", "firewall", "sshfs", "screen", "bluetooth"].indexOf(c.fix) >= 0 ? [{ kind: "auto", fix: { verb: "fix", what: c.fix } }] : []
  }
  function problemFixable(p) {
    if (!p) return false
    return problemPlan(p).length > 0 || (p.where !== "computer" && ((p.affects || []).length > 0 || !!p.opens))
  }
  function fixProblem(p, then) {
    if (!phone || !p) return
    var plan = problemPlan(p)
    if (plan.length > 0) { phone.runSteps(p.where, plan, "problem:" + problemId(p), null, function(ok) { if (ok && then) then() }); return }
    var row = featureRowsFor(phone.findDevice(p.where) || device).filter(function(r) { return (p.affects || []).indexOf(r.key) >= 0 })[0]
    if (p.opens) openStepPage("reach", p.where)
    else if (row) featureAction(row, phone.findDevice(p.where) || device)
    else openSettings()
  }
  function fixProblemWithAi(p) {
    if (!phone || !p) return
    phone.fixWithAi([aiProblemOf(p)])
    root.close()
  }
  // Using an affected action asks to fix it first: the same card over the
  // panel, with Not now. `go` is the action, carried on after a Fix.
  property var fixAsk: null               // { problem, go } while the card shows
  property int fixAskCursor: 0
  function guarded(kind, key, go) {
    var p = Model.problemForEntry(allProblems, kind, key, viewedId)
    if (!p) { go(); return }
    fixAsk = { problem: p, go: go, entry: kind + ":" + key }
    fixAskCursor = 0
  }
  function closeFixAsk() { fixAsk = null }
  function fixAskFix() {
    var a = fixAsk
    if (!a) return
    fixAsk = null
    fixProblem(a.problem, a.go)
  }
  function fixAskInfo() {
    return JSON.stringify({ open: !!fixAsk, problem: fixAsk ? fixAsk.problem.key : "", entry: fixAsk ? fixAsk.entry : "" })
  }
  // Every connected device's features, read when the panel opens (the
  // status counts them all, not only the viewed one's).
  // The viewed device's screen too, once it was set up here (adb pairs
  // kept): Wireless debugging off after a restart is a problem to say.
  function readAllFeatures() {
    if (!phone) return
    pairedDevices.forEach(function(d) { if (d.reachable === true || screenReaches(d.id)) phone.readFeatures(String(d.id)) })
    // KDE Connect away too: the screen link may still reach it.
    if (device && (appsSetUp(String(device.id)) || screenUnread(String(device.id)))) phone.readScreen(String(device.id))
  }
  // A fresh pairing has no screen state, and the features read asks adb for
  // the permissions only once it is ready: read it so Notifications can ask.
  function screenUnread(id) { return !!phone && !phone.demo && phone.screenOf(id) === null && screenOnFor(id) }
  function featureDevice() { return editingDevice && scopeDevice ? scopeDevice : device }
  // A feature's one action: every step the plugin can do, then the one only
  // the user can do (said in the row, or as the result).
  // `d`: the device (else the page's).
  function featureAction(row, d, fromPage) {
    d = d || featureDevice()
    if (!d || !phone || !row) return
    // A feature with a page of its own (From anywhere): its row opens it,
    // where the choices are; the page's Set it up runs the steps.
    if (row.page && !fromPage) { openStepPage(row.page, String(d.id)); return }
    var plan = Model.featurePlan(row)
    var rest = (row.steps || [])[plan.length]
    var id = String(d.id)
    // A step on a page of its own (the screen link's pairing): that page,
    // once every step before it is done.
    if (rest && rest.page) {
      if (plan.length === 0) openStepPage(rest.page, id)
      else phone.runSteps(id, plan, "feature:" + row.key, null, function(ok) { if (ok && root.opened) root.openStepPage(rest.page, id) })
      return
    }
    // A step in another place (Omarchy's Bluetooth, to pair): that place
    // opens once every step before it is done, and the row waits for it;
    // done there, the rest runs by itself.
    if (rest && rest.open) {
      var waiting = { text: rest.orAsk || rest.label, wait: true, waitFor: rest.item || "" }
      var openIt = function() { if (phone) phone.openPlace(rest.open) }
      if (plan.length === 0) { phone.setPending(id, row.key, Object.assign({ at: Date.now(), failed: false, tried: "" }, waiting)); openIt() }
      else phone.runSteps(id, plan, "feature:" + row.key, waiting, function(ok) { if (ok) openIt() })
      return
    }
    // What is left after them: the step only the user can do, shown in the
    // row (waiting for it where it can be seen, else Check again).
    var left = rest ? { text: rest.orAsk || rest.label, wait: rest.wait === true, waitFor: rest.wait ? rest.item || "" : "", waitLabel: rest.wait ? rest.label : "" } : null
    if (plan.length > 0) phone.runSteps(id, plan, "feature:" + row.key, left)
    else if (left) phone.setPending(id, row.key, Object.assign({ at: Date.now(), failed: false, tried: "" }, left))
  }
  function openStepPage(page, id) {
    if (page === "connection") openConnection()
    else if (page === "screen") openScreenSetup(id)
    else if (page === "reach") openReach(id)
  }
  function openReach(id) {
    if (!id) return
    if (!settingsOpen) openSettings()
    openScope("reach:" + id)
    if (phone) { phone.readFeatures(id, true); phone.runDoctor() }
  }
  // The From anywhere page's rows (Model.reachSetup's actions). Only the
  // user's own click or Enter passes typeHere, which focuses the address field.
  function reachAction(key, address, typeHere) {
    if (!phone || reachId === "") return
    var id = reachId
    var row = (featureRowsById[id] || []).filter(function(r) { return r.key === "reach" })[0]
    if (key === "setup" && row) featureAction(row, phone.findDevice(id), true)
    else if (key.indexOf("pick:") === 0 && address)
      phone.runSteps(id, [{ kind: "auto", label: "Use " + address, fix: { verb: "device", what: "reach", arg: address } }], "feature:reach")
    else if (key === "address") { if (settingsView && typeHere === true) settingsView.editReachAddress() }
    else if (key === "forget") phone.runSteps(id, [{ kind: "auto", label: "Forget its mesh address", fix: { verb: "device", what: "unreach", arg: "address" } }], "feature:reach")
    else if (key === "forgetTyped") phone.runSteps(id, [{ kind: "auto", label: "Forget the address", fix: { verb: "device", what: "unreach", arg: "typed" } }], "feature:reach")
    else if (key === "check") { phone.readFeatures(id, true); phone.runDoctor() }
  }
  // An address typed on the page (#8): KDE Connect tries it too.
  function reachAddressSet(text) {
    var t = String(text || "").trim()
    if (!phone || reachId === "" || t === "") return
    if (!Model.isIpAddress(t)) { phone.report("Not an IP address: type one such as 192.168.1.20", true); return }
    phone.runSteps(reachId, [{ kind: "auto", label: "Use " + t, fix: { verb: "device", what: "reach", arg: t } }], "feature:reach")
  }
  // Read again while the page shows: a sign-in, the phone joining the mesh.
  Timer {
    interval: 5000
    repeat: true
    running: root.opened && root.showSettings && root.reachId !== ""
    onTriggered: if (root.phone) { root.phone.readFeatures(root.reachId, true); root.phone.runDoctor() }
  }
  // A feature's switch: its own items only (Model.FEATURES' switch). KDE
  // Connect's plugins on or off for this device (it stops sending it), or
  // the plugin's own flag (Screen and apps).
  function featureSwitch(row, on) {
    var d = featureDevice()
    if (!d || !phone || !row) return
    var f = Model.FEATURES.filter(function(x) { return x.key === row.key })[0]
    if (!f) return
    if (f.switch.indexOf("own:screen") >= 0) setScreenFeature(String(d.id), on)
    if (f.switch.indexOf("own:callsHere") >= 0) {
      setCallsHere(String(d.id), on)
      // On: every step it can do after it (Bluetooth here, the match).
      if (on) Qt.callLater(function() { var r = featureRowsFor(d).filter(function(x) { return x.key === row.key })[0]; if (r) root.featureAction(r, d) })
    }
    var plugins = f.switch.filter(function(k) { return k.indexOf("plugin:") === 0 }).map(function(k) { return k.slice(7) })
    if (plugins.length === 0) return
    // The knob moves now and the work follows; one change at a time.
    if (phone.isBusy("feature:" + row.key)) return
    var id = String(d.id)
    phone.setAsked(id, row.key, on)
    if (on) featureAction(row)
    else phone.runSteps(id, [{ kind: "auto", fix: { verb: "device", what: "plugin", arg: plugins.map(function(k) { return k + "=off" }).join(",") } }],
                        "feature:" + row.key)
    // Nothing ran (a page opened, a step left to the user): the knob stays as it was.
    if (!phone.isBusy("feature:" + row.key)) phone.setAsked(id, row.key, null)
  }
  // Fix all, for what the page is about: Settings' status everything (this
  // computer first, its password asked once), This computer its checks, a
  // device's page that device's features.
  // A check ignored is not fixed either.
  function computerFixSteps() {
    return Model.connectionRows(setupChecks, ignoredChecks)
      .filter(function(c) { return !c.ok && !c.optional && !c.ignored && ["install", "start", "firewall"].indexOf(c.fix) >= 0 })
      .map(function(c) { return { kind: "auto", fix: { verb: "fix", what: c.fix } } })
  }
  // The status fixes what it lists (the problems), nothing it did not show;
  // a device's page every feature on it.
  function fixAllPlans() {
    var connected = pairedDevices.filter(function(d) { return d.reachable === true || screenReaches(d.id) })
    if (editingDevice && scopeDevice) return [{ id: String(scopeDevice.id), steps: Model.fixAllPlan(featureRowsFor(scopeDevice)) }]
    var computer = computerFixSteps()
    // No device to read again after: "this computer" runs it.
    if (settingsScope === "connection") return [{ id: "computer", steps: computer }]
    var plans = connected.map(function(d) {
      return { id: String(d.id), steps: Model.problemsPlan(allProblems.filter(function(p) { return p.where === String(d.id) })) }
    })
    return [{ id: "computer", steps: computer }].concat(plans)
  }
  // One after another: one password card at a time, this computer first.
  function fixAll() {
    if (!phone) return
    var plans = fixAllPlans().filter(function(p) { return p.steps.length > 0 })
    if (plans.length === 0) { phone.report("Nothing to fix here", false); return }
    function run(i) { if (i < plans.length) phone.runSteps(plans[i].id, plans[i].steps, "fixAll", null, function() { run(i + 1) }) }
    run(0)
  }
  readonly property int fixAllCount: fixAllPlans().reduce(function(n, p) { return n + p.steps.length }, 0)
  function ignoreCheck(key, on) {
    var next = ignoredChecks.filter(function(k) { return k !== key })
    if (on) next.push(key)
    persistSettings({ ignoredChecks: next.length > 0 ? next : undefined })
  }
  // Nothing to show on the main page without them: KDE Connect missing or
  // down (the panel opens on the first run's card: this computer made ready
  // in one step), or nothing paired (it opens on Add a device).
  readonly property string openingScope: !phone || !snapshot ? "" : (!phone.daemon ? (phone.daemonAutoPending ? "" : "ready") : (pairedDevices.length === 0 ? "addDevice" : ""))
  // KDE Connect stopped on a computer set up before: started here while the
  // panel is open (Service.autoStartDaemon); the card comes only if that failed.
  readonly property bool autoStartDue: opened && !!phone && phone.daemonAutoPending && phone.daemonAuto === ""
  onAutoStartDueChanged: if (autoStartDue) Qt.callLater(function() { if (phone) phone.autoStartDaemon() })
  readonly property bool autoStartFailed: opened && !!phone && !phone.daemon && phone.daemonAuto === "tried"
  onAutoStartFailedChanged: if (autoStartFailed && !showSettings) openReady()
  // The first run's one step: everything any feature needs here, under one
  // password after its card (bridge `fix ready`), KDE Connect started, then
  // on to pairing.
  function getReady() {
    if (!phone || phone.isBusy("ready")) return
    phone.runSteps("computer", [{ kind: "auto", label: "Get this computer ready", fix: { verb: "fix", what: "ready" } },
                                { kind: "auto", label: "Start KDE Connect", fix: { verb: "fix", what: "start" } }], "ready", null,
                   function(ok) { if (ok && root.opened && root.showSettings && root.settingsScope === "ready") root.openScope("addDevice") })
  }
  function openReady() {
    if (!settingsOpen) openSettings()
    openScope("ready")
  }
  // The viewed device away: where it was and what Reconnect found; its
  // likely causes shown on Why? (not kept: each opening starts without).
  property bool awayWhy: false
  // The viewed device away: where it was and what Reconnect found.
  readonly property var awayInfo: Model.awayState(device, phone ? phone.shownNetwork : "", phone ? phone.searchedAt : 0,
                                                  phone ? phone.awayClock : Date.now(),
                                                  phone && device && phone.featureReports[String(device.id)] ? phone.featureReports[String(device.id)].network : null)
  function openConnection() {
    if (!settingsOpen) openSettings()
    openScope("connection")
  }
  function openAddDevice() {
    if (!settingsOpen) openSettings()
    openScope("addDevice")
  }
  // Every key the panel answers to (#194, #352): an overlay on the page the
  // user is on, from ? , the page menu or its row in Settings. The page under
  // it keeps its keys, so they can be tried; the overlay is not a page on the
  // stack. It opens on the group for where the user is, unfolded, and follows
  // them while they move. Shift+J / Shift+K go through the groups, Shift+O (or
  // a group's Open) goes to its place, ? and Esc close it.
  property bool keysOpen: false
  property int keysCursor: 0
  property int keysUnfolded: 0
  readonly property var keysGroups: Model.keysRows()
  readonly property int keysPlaceIndex: Model.keysGroupIndex({
    page: settingsOpen ? "settings" : messagesOpen ? "messages" : contactsOpen ? "contacts" : appsOpen ? "apps" : "main",
    editing: editing, section: mainView && cursorActive ? focusSection : "" })
  onKeysPlaceIndexChanged: if (keysOpen) keysShowGroup(keysPlaceIndex)
  function keysShowGroup(i) { keysCursor = i; keysUnfolded = i }
  function openKeys() {
    if (keysOpen) return
    keysShowGroup(keysPlaceIndex)
    keysOpen = true
  }
  function closeKeys() { keysOpen = false }
  function toggleKeys() { if (keysOpen) closeKeys(); else openKeys() }
  function keysMove(step) { keysShowGroup(Math.max(0, Math.min(keysGroups.length - 1, keysCursor + step))) }
  // A click on a header folds its group, or unfolds it and takes the cursor.
  function keysClicked(i) {
    keysCursor = i
    keysUnfolded = keysUnfolded === i ? -1 : i
  }
  // A group's Open: the overlay closes and the place shows, marked.
  function keysOpenGroup(i) {
    var g = keysGroups[i]
    if (!g || !g.place) return
    closeKeys()
    goToPlace(g.place)
  }
  function goToPlace(place) {
    var page = place.page
    if ((page === "messages" || page === "contacts") && !navKeyValid(page)) {
      if (phone) phone.report("Not available on this device", false)
      return
    }
    var there = page === "main" ? mainView : page === "messages" ? messagesOpen : page === "contacts" ? contactsOpen : settingsOpen
    if (!there) {
      if (page === "messages") openMessagesView(-1)
      else if (page === "contacts") openContactsView()
      else if (page === "settings") openSettings()
      else { editing = false; settingsOpen = false; messagesOpen = false; contactsOpen = false; appsOpen = false }
    }
    markPlace(place)
  }
  // The place Open landed on is marked once it shows: after the page change
  // has settled, a section brought into view first.
  property var pendingMark: null
  property string markedSection: ""
  function markPlace(place) {
    pendingMark = place
    if (targetPage === shownPage && !pageSwap.running && !navPending) fireMark()
  }
  onSettledChanged: if (settled && pendingMark) fireMark()
  function fireMark() {
    var place = pendingMark
    pendingMark = null
    var section = place.page === "main" && place.section !== "" && drawnSections.indexOf(place.section) >= 0 ? place.section : ""
    markedSection = section
    if (section !== "" && panelFlick && sectionsBox) {
      var y = sectionsBox.mapToItem(panelFlick.contentItem, 0, sectionsBox.topOf(section)).y
      var h = sectionsBox.items[section].height
      var margin = Style.space(12)
      if (y < panelFlick.contentY || y + h > panelFlick.contentY + panelFlick.height)
        glidePage(Math.max(0, Math.min(Math.max(0, panelFlick.contentHeight - panelFlick.height), y - margin)))
    }
    var mark = section !== "" ? sectionMark : pageMark
    mark.pulse()
  }
  function keysInfo() {
    return JSON.stringify({ open: keysOpen, cursor: keysCursor, unfolded: keysUnfolded, here: keysPlaceIndex, group: keysGroups[keysCursor].group,
                            opens: keysGroups[keysCursor].place || null, marked: markedSection })
  }
  // A pairing on Add a device that completes: its card says so in place
  // (✓ Paired with …) for a moment, then the panel goes to the device's
  // page. No toast: the card and the page say it. Adding another is the
  // gear → Add a device again.
  property var pairingIds: ({})       // id -> "request" | "available": cards shown here
  property var justPaired: null       // { id, title, glyph, kind }
  // A pairing asked here: when it started (the card counts down KDE
  // Connect's 30 s), and what became of one that was not accepted in time
  // (said on its row, in place). A cancel the user pressed says nothing.
  property var pairingSince: ({})     // id -> ms
  property var pairingNotes: ({})     // id -> "Not accepted in time"
  property var pairingCancelled: ({}) // id -> true
  property real pairClock: Date.now()
  Timer {
    running: root.opened && root.showSettings && root.settingsScope === "addDevice" && Object.keys(root.pairingSince).length > 0
    interval: 1000
    repeat: true
    onTriggered: root.pairClock = Date.now()
  }
  function cancelPairing(id) {
    var c = Object.assign({}, pairingCancelled)
    c[String(id)] = true
    pairingCancelled = c
    if (phone) phone.rejectPairing(id)
  }
  function pairWithHere(id) {
    var n = Object.assign({}, pairingNotes)
    delete n[String(id)]
    pairingNotes = n
    if (phone) phone.pairWith(id)
  }
  function isPaired(id) {
    for (var i = 0; i < pairedDevices.length; i++) if (String(pairedDevices[i].id) === String(id)) return true
    return false
  }
  onSettingsRowsChanged: {
    if (settingsScope !== "addDevice") return
    var next = Object.assign({}, pairingIds), since = Object.assign({}, pairingSince), notes = Object.assign({}, pairingNotes)
    var cancelled = Object.assign({}, pairingCancelled), changed = false
    var waiting = {}
    settingsRows.forEach(function(r) {
      if ((r.kind === "request" || r.kind === "available") && r.pairKey) {
        waiting[r.id] = true
        if (next[r.id] !== r.kind) { next[r.id] = r.kind; changed = true }
        if (r.kind === "available" && !since[r.id]) { since[r.id] = Date.now(); changed = true }
      }
    })
    // A pairing asked here that is no longer waiting and not paired: KDE
    // Connect gave up on it (30 s), unless the user cancelled it.
    Object.keys(since).forEach(function(id) {
      if (waiting[id] || isPaired(id)) return
      if (!cancelled[id]) notes[id] = "Not accepted in time"
      delete since[id]
      delete next[id]
      delete cancelled[id]
      changed = true
    })
    if (changed) { pairingIds = next; pairingSince = since; pairingNotes = notes; pairingCancelled = cancelled; pairClock = Date.now() }
  }
  onPairedDevicesChanged: {
    // Down to one device on the list: its page instead. The device whose
    // page this was is gone (unpaired): the list, or Add a device when none
    // is left.
    if (settingsScope === "root" && pairedDevices.length === 1) targetScope = settingsHome("root")
    else if (settingsOpen && (screenId !== "" || reachId !== "" ? !isPaired(screenId !== "" ? screenId : reachId)
                              : !scopeDevice && ["root", "defaults", "connection", "addDevice", "ready"].indexOf(settingsScope) < 0))
      targetScope = pairedDevices.length === 0 ? "addDevice" : settingsHome("root")
    if (!opened || !showSettings || settingsScope !== "addDevice") return
    for (var i = 0; i < pairedDevices.length; i++) {
      var d = pairedDevices[i], kind = pairingIds[String(d.id)]
      if (!kind) continue
      var next = Object.assign({}, pairingIds)
      delete next[String(d.id)]
      pairingIds = next
      justPaired = { id: String(d.id), title: Model.deviceLabel(d), glyph: Model.deviceGlyph(d), kind: kind }
      pairedMove.restart()
      return
    }
  }
  Timer {
    id: pairedMove
    interval: 1200
    onTriggered: {
      var p = root.justPaired
      root.justPaired = null
      if (!p || !root.opened || !root.showSettings || root.settingsScope !== "addDevice") return
      // Paired: on to its main page; what it needs is asked where it shows.
      if (root.phone) root.phone.view(p.id)
      root.closeSettings()
      if (root.phone) root.phone.readFeatures(p.id)
    }
  }
  // While Add a device shows, it looks for new devices.
  Timer {
    running: root.opened && root.showSettings && root.settingsScope === "addDevice"
    interval: 30000
    repeat: true
    triggeredOnStart: true
    onTriggered: if (root.phone) root.phone.searchDevices(true)
  }

  readonly property var settingsRows: screenId !== "" ? Model.screenRows(screenSetup)
    : reachId !== "" ? Model.reachRows(reachSetup)
    : settingsScope === "connection" ? Model.connectionRows(setupChecks, ignoredChecks)
    : settingsScope === "ready" ? Model.readyRows(setupChecks)
    : settingsScope === "addDevice" ? Model.addDeviceRows(Model.devicesListRows(snapshot, profilesRead, lowPercent))
    : Model.settingsPageRows({
    scope: editingDevice ? "device" : (settingsScope === "defaults" ? "defaults" : "root"),
    single: singleDevice,
    problems: allProblems,
    devices: Model.devicesListRows(snapshot, profilesRead, lowPercent, hereOnlyLines),
    identity: scopeProfile ? { nickname: scopeProfile.nickname, icon: scopeProfile.icon, glyph: Model.deviceIcon(scopeDevice, scopeProfile),
                               bar: scopeProfile.bar, showInPanel: scopeProfile.showInPanel } : null,
    edit: editProfile,
    can: scopeDevice ? scopeDevice.can : (device ? device.can : null),
    features: editingDevice ? featureRowsFor(scopeDevice) : null
  })

  // With one device Settings' first page is its page: the list is never
  // shown for one (a resume, the demo's devices changing under it).
  function settingsHome(scope) { return scope === "root" && pairedDevices.length === 1 ? String(pairedDevices[0].id) : scope }
  // A device's page: what it can do and where its screen stands, read now.
  function readScopeDevice(scope) {
    if (phone && phone.findDevice(scope)) { phone.readFeatures(scope); if ((screenInstalled || screenUnread(scope)) && screenOnFor(scope)) phone.readScreen(scope) }
  }
  function openScope(scope) {
    scope = settingsHome(scope)
    targetScope = scope
    settingsIndex = 0
    readScopeDevice(scope)
    iconPicking = false
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }
  // A demo leaves nothing in the settings: its edits are never written to
  // shell.json (persistSettings); entering it keeps a copy of this
  // widget's entry (on the service, shared by every monitor's panel), and
  // leaving it writes that copy back, undoing anything changed meanwhile,
  // defaults included. Keys added during the demo go.
  function enterDemo(kind) {
    if (!phone) return
    if (!phone.demo || phone.settingsBeforeDemo === null) phone.settingsBeforeDemo = JSON.parse(JSON.stringify(root.settings || {}))
    phone.showDemo(kind)
  }
  // ---- Preview: a demo phone before any device is set up (#62) ----
  // The demo, entered from the setup checks, with a strip saying so. Nothing
  // in it reaches a device; leaving it puts every setting back.
  // Where the preview began (Add a device, or the main page), for Back to setup.
  property string previewFrom: ""
  function startPreview() {
    if (!phone || phone.preview) return
    previewFrom = settingsOpen ? settingsScope : "main"
    enterDemo("")
    phone.preview = true
    settingsOpen = false
    messagesOpen = false
    contactsOpen = false
    appsOpen = false
    if (panelFlick) panelFlick.contentY = 0
  }
  function endPreview() {
    if (!phone || !phone.preview) return
    phone.showLive()
    leaveDemo()
  }
  // Back to setup: out of the preview, onto the page it began from.
  // One page change: whatever the preview had open (its messages, editing
  // its page) gives way to the page it began from, and the demo turns live
  // at the change's midpoint, while no page shows: the fading page never
  // shows the real phone's data. On the same page, the page fades out and
  // back in around the swap.
  // Turning the demo live rebuilds the whole panel for the real device
  // (about 0.1 s): done in the middle of a page change, it froze the change
  // and the slide-in then jumped. So the page is captured first and shown
  // still while the demo turns live underneath (a click's latency, nothing
  // moving), and only then does the change run, on a fresh clock
  // (previewSwap): the still fades out, the real page comes in, and the
  // panel's size follows at the same beat.
  property bool previewLeaving: false
  function backToSetup() {
    if (!opened || previewLeaving) { if (!opened) finishBackToSetup(); return }
    previewLeaving = true
    previewStrip.held = true
    cardWidth = cardWidth
    cardHeight = cardHeight
    pageHost.grabToImage(function(result) {
      pageStill.source = result.url
      pageStill.visible = true
      pageColumn.opacity = 0
      finishBackToSetup()
      Qt.callLater(function() { previewSwap.restart() })
    }, Qt.size(pageHost.width * pageHost.dpr, pageHost.height * pageHost.dpr))
  }
  function finishBackToSetup() {
    var from = previewFrom
    if (editing) stopEditing()
    if (from !== "" && from !== "main") { openSettings(); openScope(from) }
    else { messagesOpen = false; contactsOpen = false; appsOpen = false; settingsOpen = false }
    endPreview()
  }

  readonly property bool canPreview: !!snapshot && !device && !!phone && !phone.preview
  // A real device connecting ends the preview: the panel shows it instead.
  readonly property bool liveConnected: !!phone && !!phone.liveSnapshot
    && (phone.liveSnapshot.devices || []).some(function(d) { return d && d.paired === true && d.reachable === true })
  onLiveConnectedChanged: if (liveConnected) endPreview()

  function leaveDemo() {
    var before = phone ? phone.settingsBeforeDemo : null
    if (!before) { forgetDemoProfiles(); return }
    phone.settingsBeforeDemo = null
    if (JSON.stringify(before) === JSON.stringify(root.settings || {})) return
    var values = {}
    for (var k in root.settings) if (k !== "id") values[k] = before[k]
    for (var b in before) if (b !== "id") values[b] = before[b]
    persistSettings(values)
  }

  // Without a copy (a demo entered before this was kept): profiles and order
  // written for demo devices (made-up ids) are removed.
  function forgetDemoProfiles() {
    var devs = settings && settings.devices && typeof settings.devices === "object" ? settings.devices : {}
    var order = settings && settings.deviceOrder !== undefined ? Model.asList(settings.deviceOrder) : null
    var demoIds = Object.keys(devs).filter(function(k) { return k.indexOf("demo") === 0 })
    var orderHasDemo = !!order && order.some(function(k) { return String(k).indexOf("demo") === 0 })
    var emptyLeft = (settings && settings.devices !== undefined && Object.keys(devs).length === 0) || (!!order && order.length === 0)
    if (demoIds.length === 0 && !orderHasDemo && !emptyLeft) return
    var next = Object.assign({}, devs)
    demoIds.forEach(function(k) { delete next[k] })
    var left = order ? order.filter(function(k) { return String(k).indexOf("demo") !== 0 }) : []
    // Nothing left: the keys go (undefined is not written), as before the demo.
    persistSettings({ devices: Object.keys(next).length > 0 ? next : undefined, deviceOrder: left.length > 0 ? left : undefined })
  }
  function settingsInfo() {
    return JSON.stringify({ scope: editingDevice ? "device" : settingsScope, title: heroDevice ? Model.deviceTitle(heroDevice, heroProfile) : "",
      rows: settingsRows.map(function(r) { return r.kind + (r.key ? ":" + r.key : "") + (r.id ? ":" + r.id : "") }) })
  }
  function reachInfo() {
    var s = reachSetup
    return JSON.stringify(s ? { state: s.state, line: s.line, now: s.now, notes: s.notes,
      current: s.steps.filter(function(x) { return x.current }).map(function(x) { return x.key }),
      actions: s.actions.map(function(a) { return a.key }) } : { scope: settingsScope })
  }
  function screenInfo() {
    var s = screenSetup
    return JSON.stringify(s ? { state: s.state, line: s.line, current: s.steps.filter(function(x) { return x.current }).map(function(x) { return x.key }),
      pairing: s.pairingNote, qr: s.showQr, actions: s.actions.map(function(a) { return a.key }) } : { scope: settingsScope })
  }
  // A change to what the page edits: the device's profile on its page, else
  // the flat keys (the defaults).
  function persistScoped(values) {
    if (editingDevice) persistDeviceProfile(String(scopeDevice.id), values)
    else persistSettings(values)
  }
  function persistDeviceProfile(id, values) {
    var idx = -1
    for (var i = 0; i < pairedDevices.length; i++) if (String(pairedDevices[i].id) === String(id)) idx = i
    var entry = Model.withProfile(root.settings, String(id), values, idx === 0)
    persistSettings({ devices: entry.devices })
  }
  // Identity is always the device's own, with one device too.
  function setIdentity(values) {
    if (scopeDevice) persistDeviceProfile(String(scopeDevice.id), values)
  }
  // A group's settings back to the defaults, on a device's page.
  function resetGroup(group) {
    var keys = Model.SETTING_GROUPS[group] || []
    var values = {}
    keys.forEach(function(k) { values[k] = null })
    persistScoped(values)
  }
  function moveDevice(id, delta) {
    var ids = Model.movedOrder(snapshot, profilesRead, id, delta)
    var entry = Model.withDeviceOrder(root.settings, snapshot, ids)
    persistSettings({ deviceOrder: entry.deviceOrder, devices: entry.devices || {} })
    Qt.callLater(function() {
      for (var i = 0; i < settingsRows.length; i++)
        if (settingsRows[i].kind === "device" && settingsRows[i].id === String(id)) { settingsIndex = i; return }
    })
  }
  function cycleBarPlace() {
    var order = ["always", "attention", "never"]
    var at = order.indexOf(scopeProfile ? (scopeProfile.bar === "own" ? "always" : scopeProfile.bar) : "always")
    setIdentity({ bar: order[(at + 1) % order.length] })
  }
  property bool iconPicking: false
  // The header names the device a settings page is about (its page, its
  // Screen and apps), else none: Settings, For all devices, This computer
  // and Add a device read Devices, with the plugin's own glyph.
  readonly property bool heroNeutral: showSettings && screenId === "" && reachId === "" && !editingDevice
  readonly property var heroDevice: heroNeutral ? null : (showSettings && screenDevice ? screenDevice : showSettings && reachDevice ? reachDevice
    : (showSettings && editingDevice ? scopeDevice : device))
  readonly property var heroProfile: heroNeutral ? null : (showSettings && editingDevice ? scopeProfile : profile)
  // The nickname field has focus (typing goes to it, not to the keys).
  property bool nicknameFocused: false

  readonly property color foreground: bar ? bar.foreground : Color.foreground
  readonly property color urgent: bar ? bar.urgent : Color.urgent
  readonly property color dim: Qt.darker(foreground, 1.55)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property int lowPercent: {
    var n = parseInt(String(setting("lowBatteryPercent", 15)), 10)
    return isFinite(n) ? n : 15
  }

  // The notification whose reply field is open, by id; "" when none.
  property string replyingTo: ""
  property bool replyFocused: false

  // The send-text composer under the shortcuts, and whether its field has
  // focus (the key catcher stands aside). What is typed stays in memory until
  // it is sent, like a message draft; the composer itself opens closed.
  property bool composing: false
  property bool composerFocused: false

  // ---- Calls (Service.call): a device ringing, or a call missed ----
  readonly property var call: phone ? phone.call : null
  // The device the call came to (not always the viewed one).
  readonly property var callDevice: {
    if (!call || !phone) return null
    for (var i = 0; i < pairedDevices.length; i++) if (String(pairedDevices[i].id) === call.device) return pairedDevices[i]
    return null
  }
  readonly property var callProfile: callDevice ? Model.resolveProfile(profilesRead, callDevice, pairedDevices.length > 0 && pairedDevices[0].id === callDevice.id) : null
  // Text back: on the call's device, its conversation with the caller when
  // there is one, else a new message to the number. Only the user's click
  // passes typeHere, so only it focuses the composer.
  function textBack(c, typeHere) {
    if (!c || !phone) return
    phone.closeCall()
    if (device && String(device.id) !== c.device) phone.view(c.device)
    // Not the conversation left open: opening it would mark it seen.
    openMessagesView(-1, false, true)
    Qt.callLater(function() { if (messagesView) messagesView.textTo(c.number, c.who, typeHere === true) })
  }
  // A contact's Message: only the user's click or Enter passes typeHere.
  function messageContact(number, who, typeHere) {
    openMessagesView(-1, false, true)
    Qt.callLater(function() { if (messagesView) messagesView.textTo(number, who, typeHere === true) })
  }
  function callBack(c) {
    if (!c || !phone) return
    phone.closeCall()
    phone.placeCall(c.device, c.number)
  }
  // Calls through Bluetooth (#59): the card answers, holds and hangs up
  // while the device is connected for calls and its Calls here is on.
  readonly property bool callReady: !!call && !!phone && phone.callsReady(call.device)
  readonly property bool callMuted: !!call && !!phone && phone.isCallMuted(call.device)
  readonly property var callButtons: Model.callActions(call, callReady, callDevice ? callDevice.can : null, callMuted)
  // A missed call offers Calls here while it is not set up (#271): the
  // Calls here row's own click, or No thanks (its switch off).
  readonly property var callOffer: callDevice ? Model.callOffer(call, featureRowsFor(callDevice)) : null
  function callOfferPress(key) {
    var d = callDevice
    if (!d || !phone) return
    var id = String(d.id)
    if (key === "none") { setCallsHere(id, false); return }
    if (key === "open") { openSettings(); openScope(id); return }
    var row = featureRowsFor(d).filter(function(r) { return r.key === "callsHere" })[0]
    if (row) featureAction(row, d)
  }
  // The keypad, open on the user's click, closed when the call is over.
  property bool callKeypad: false
  // The call's volume here as the user left it (-1: the device's level).
  property int callVolume: -1
  onCallChanged: if (!call || (call.state !== "active" && call.state !== "held" && call.state !== "dialing")) { callKeypad = false; callVolume = -1 }
  // A call's time, counted while it shows.
  property real callNow: Date.now()
  Timer {
    running: !!root.call && (root.call.state === "active" || root.call.state === "held") && root.opened
    interval: 1000
    repeat: true
    triggeredOnStart: true
    onTriggered: root.callNow = Date.now()
  }
  function setCallVolume(v) {
    callVolume = Math.round(v)
    if (phone && call) phone.callAction("volume", call, callVolume)
  }
  // Only the user's click passes typeHere, which focuses the text back composer.
  function callPress(key, typeHere) {
    var c = call
    if (!c || !phone) return
    if (key === "close") { phone.closeCall(); return }
    if (key === "text") { textBack(c, typeHere === true); return }
    if (key === "callBack") { callBack(c); return }
    if (key === "keypad") { callKeypad = !callKeypad; return }
    phone.callAction(key, c)
  }

  // ---- Editing the page in place (docs/design/multi-device.md) ----
  // The viewed device's page edits itself: each section becomes a bar with
  // a grip and its switch, every shortcut shows (drag the chosen ones,
  // click to add or take away), and Done ends it. Changes go to the viewed
  // device's profile (with one device, the flat keys). Fresh on every open.
  property bool editing: false
  // Edits show at once (the page, the pill); Esc puts back what was there
  // when editing began, ✓ and E keep them. What editing can change: the
  // profiles (several devices) or the flat keys (one device).
  readonly property var editKeys: ["devices", "sectionOrder", "showShortcuts", "showApps", "pinnedApps", "showMedia", "showNotifications", "showPhotos", "showReceived",
                                   "shortcuts", "barIndicators", "batteryLowOnly", "showCalls"]
  property var editBefore: null
  function startEditing() {
    if (!showMain) { settingsOpen = false; messagesOpen = false; contactsOpen = false; appsOpen = false }
    composing = false
    composerFocused = false
    replyingTo = ""
    var before = {}
    for (var i = 0; i < editKeys.length; i++) before[editKeys[i]] = root.settings ? root.settings[editKeys[i]] : undefined
    editBefore = JSON.parse(JSON.stringify(before))
    editing = true
    cursorActive = false
    if (panelFlick) panelFlick.contentY = 0
  }
  function stopEditing() { editing = false; editBefore = null; Qt.callLater(function() { keyCatcher.forceActiveFocus() }) }
  function cancelEditing() {
    var before = editBefore
    stopEditing()
    if (!before) return
    var values = {}, changed = false
    for (var i = 0; i < editKeys.length; i++) {
      var k = editKeys[i]
      if (JSON.stringify(before[k]) === JSON.stringify(root.settings ? root.settings[k] : undefined)) continue
      values[k] = before[k]
      changed = true
    }
    if (!changed) return
    persistSettings(values)
    if (phone) phone.report("Changes undone", false)
  }
  function toggleEditing() { if (editing) stopEditing(); else startEditing() }
  // A right-click on a chip in the bar: the panel on that device, editing
  // its page (the bar strip leads it). Switching device ends editing, so a
  // switch carries it over.
  property bool editOnArrival: false
  function editFromBar(id) {
    var key = String(id || "")
    if (!opened) {
      if (phone && key !== "") phone.requestView(key)
      openFromHotkey()
      startEditing()
    } else if (key === "" || !device || String(device.id) === key) {
      startEditing()
    } else {
      editOnArrival = true
      switchDevice(key, true)
    }
  }

  // Right-click on the main page: a small menu (Edit page, Settings), as a
  // right-click on the Plasma desktop offers Enter Edit Mode. `menuAt` is
  // where it opens, in the panel's coordinates.
  property bool pageMenuOpen: false
  property point menuAt: Qt.point(0, 0)
  function openPageMenu(x, y) { menuAt = Qt.point(x, y); pageMenuOpen = true }
  function closePageMenu() { pageMenuOpen = false }

  // An entry of the page menu: every glyph's ink sits centred in one slot,
  // as wide as the widest ink (menuGlyphSlot; an icon's ink can be wider than
  // its advance), so the labels start in one straight column (#555). The
  // Button keeps the label, the hover and the click.
  function menuGlyphInk(glyph) { return Math.ceil(menuGlyphs.tightBoundingRect(glyph).width) }
  readonly property real menuGlyphSlot: Math.max(menuGlyphInk(Model.GLYPH.edit), menuGlyphInk(Model.GLYPH.screen),
                                                 menuGlyphInk(Model.GLYPH.settings), menuGlyphInk(Model.GLYPH.keyboard))
  component MenuEntry: Button {
    id: entry
    property string glyph: ""
    width: parent ? parent.width : implicitWidth
    leftAlign: true
    leftPadding: horizontalPadding + root.menuGlyphSlot + Style.spacing.controlGap
    implicitWidth: Math.ceil(labelWidth.advanceWidth) + leftPadding + horizontalPadding + _reservedBorderLeft + _reservedBorderRight
    foreground: root.foreground
    fontFamily: root.fontFamily
    fontSize: Style.font.bodySmall
    OpticalGlyph {
      x: entry._reservedContentLeftInset - Style.spacing.controlGap - root.menuGlyphSlot
      width: root.menuGlyphSlot
      height: parent.height
      text: entry.glyph
      color: entry.foreground
      fontFamily: entry.fontFamily
      fontSize: Style.font.icon
    }
    TextMetrics { id: labelWidth; text: entry.text; font.family: entry.fontFamily; font.pixelSize: entry.fontSize }
  }

  // A section's Layout switch, from the page.
  function sectionFlag(key) { var l = Model.layoutBySection(key); return l ? l.key : "" }
  function toggleSectionShown(key) {
    var flag = sectionFlag(key)
    if (flag === "") return
    var values = {}
    values[flag] = !profile[flag]
    persistProfile(values)
  }
  function toggleShortcutOnPage(key) { persistProfile({ shortcuts: Model.toggleShortcut(shortcutOrder, key) }) }
  // The viewed device's chip in the bar, from the page.
  readonly property var barOrder: Model.normalizeBarIndicators(profile.barIndicators)
  function toggleBarOnPage(key) { persistProfile({ barIndicators: Model.toggleBarIndicator(barOrder, key) }) }
  function toggleBarFlagOnPage(key) {
    var values = {}
    values[key] = profile[key] !== true
    persistProfile(values)
  }

  // One cursor for keyboard and mouse, as in the stock panels.
  property bool cursorActive: false
  property string focusSection: "actions"
  property int actionIndex: 0

  // Media is a carousel, like the phone's own media card: the active player
  // shows, the others are a swipe away. `browsedName` is the player the user
  // paged to (its D-Bus name), cleared on every open so the panel always opens
  // on the active one, and kept while open so a player starting elsewhere does
  // not yank the card away from the one being looked at.
  property string browsedName: ""
  readonly property int shownPlayer: {
    var ps = players
    if (browsedName !== "")
      for (var i = 0; i < ps.length; i++) if (ps[i].dbusName === browsedName) return i
    var active = phone ? phone.activePlayer : null
    for (var j = 0; j < ps.length; j++) if (ps[j] === active) return j
    return 0
  }
  readonly property var shownPlayerObject: players.length > 0 ? players[Math.min(shownPlayer, players.length - 1)] : null

  // Live offset while a card is dragged sideways, and whether a drag is on.
  // Cards built since the shell started; a check that the carousel is not
  // torn down and rebuilt on a play-state change (it blinked once).
  property int cardsBuilt: 0

  property real swipeOffset: 0
  property bool swiping: false

  function showPlayer(index) {
    if (players.length === 0) return
    var i = Math.max(0, Math.min(players.length - 1, index))
    browsedName = String(players[i].dbusName || "")
  }

  function dragCarousel(dx) {
    swiping = true
    // Resist past either end, the way a phone carousel does.
    var atStart = shownPlayer === 0 && dx > 0
    var atEnd = shownPlayer === players.length - 1 && dx < 0
    swipeOffset = atStart || atEnd ? dx * 0.25 : dx
  }

  function endCarouselDrag(dx) {
    swiping = false
    swipeOffset = 0
    if (Math.abs(dx) >= Style.space(60)) showPlayer(shownPlayer + (dx < 0 ? 1 : -1))
  }
  property int notifIndex: 0

  // The device whose Unpair is armed (two presses on Unpair).
  property string unpairArmed: ""
  Timer { id: unpairDisarm; interval: 6000; onTriggered: root.unpairArmed = "" }

  // Folded sections, from this widget's settings; folded on the user's click.
  // The main page's sections fold per device (the viewed device's profile);
  // the settings page's groups fold once for all.
  readonly property var collapsed: Model.collapsedState(setting("collapsed", null))
  readonly property var pageSections: ["devices", "actions", "media", "notifications"]
  function isCollapsed(key) {
    return pageSections.indexOf(key) >= 0 ? profile.collapsed[key] === true : collapsed[key] === true
  }
  // Only folded sections are stored; unfolding drops the key.
  function toggleCollapsed(key) {
    var perDevice = pageSections.indexOf(key) >= 0
    var next = Object.assign({}, perDevice ? profile.collapsed : collapsed)
    if (next[key] === true) delete next[key]
    else next[key] = true
    if (perDevice) persistProfile({ collapsed: next })
    else persistSettings({ collapsed: next })
  }

  // A change to the viewed device's own profile. With one device there is
  // nothing to tell apart: it is written as today's flat keys (the defaults).
  function persistProfile(values) {
    if (!manyDevices || !device) { persistSettings(values); return }
    var entry = Model.withProfile(root.settings, String(device.id), values, phone ? phone.deviceIndex === 0 : false)
    persistSettings({ devices: entry.devices })
  }

  // The conversation last open in messages, per device, so the messages
  // view comes back to it (UI state persists: see AGENTS.md).
  readonly property var lastThreads: {
    var v = setting("lastThread", null)
    return v && typeof v === "object" && !Array.isArray(v) ? v : ({})
  }
  // Messages: unread only, remembered like the rest of the UI state.
  readonly property bool unreadOnly: setting("unreadOnly", false) === true
  function toggleUnreadOnly() { persistSettings({ unreadOnly: !unreadOnly }) }
  Binding { target: root.sms; property: "unreadOnly"; value: root.unreadOnly; when: !!root.sms }

  function rememberThread(tid) {
    if (phone && phone.demo) return
    if (!device || tid === undefined || tid < 0 || lastThreads[device.id] === tid) return
    var next = Object.assign({}, lastThreads)
    next[device.id] = tid
    persistSettings({ lastThread: next })
  }

  // The card last open in contacts, per device, so the page comes back to it
  // (what lastThread is for messages). Memory only, never this widget's
  // shell.json entry: a card's id names a person, as a message draft is
  // their words, and neither is written down (AGENTS.md).
  property var lastContacts: ({})
  // Only a card opened is kept: the id goes empty when the reader changes
  // device, which is no reason to forget where the user was.
  function rememberContact(id) {
    if (!device || (phone && phone.demo) || String(id || "") === "") return
    if (lastContacts[device.id] === String(id)) return
    var next = Object.assign({}, lastContacts)
    next[device.id] = String(id)
    lastContacts = next
  }
  // Back to that card when the page opens on the device again. The cards may
  // still be on their way, so this runs again when they land.
  function restoreContact() {
    if (!contactsOpen || !contacts || !device || !contacts.ready) return
    if (contacts.openId !== "") return
    var last = lastContacts[device.id]
    if (last === undefined) return
    contacts.openContact(String(last))
    // In view, not marked: it is where the user was.
    if (contactsView) contactsView.landOn(String(last), false)
  }
  Connections {
    target: root.contacts
    function onOpenIdChanged() { root.rememberContact(root.contacts ? root.contacts.openId : "") }
    function onReadyChanged() { root.restoreContact() }
  }

  // Viewing a device (a tab, a chip, the Devices section, IPC). Not stored:
  // the panel opens by the order's rule (Service.viewOnOpen).
  function selectDevice(id) { switchDevice(id) }

  // Changes the viewed device like a page change: the page slides out, the
  // device swaps while nothing shows, and its page slides in, from the side
  // of its tab.
  property string pendingDevice: ""
  property int deviceDirection: 1
  // On the Messages page a tab switches whose texts are read: a device
  // without text messages is not one to switch to there (its tab is dimmed
  // and says so). `leaveMessages` (a chip in the bar: "show me this
  // device") goes to its main page instead.
  function hasTexts(d) { return !!d && !!d.can && d.can.sms === true }
  // A device that lets its contacts leave it (KDE Connect's contacts plugin).
  function hasCards(d) { return !!d && !!d.can && d.can.contacts === true }
  function switchDevice(id, leaveMessages) {
    if (!phone || !id || (device && String(device.id) === String(id))) return
    var target = phone.findDevice(id)
    if (messagesOpen && target && !hasTexts(target)) {
      if (leaveMessages === true) closeMessagesView()
      else { phone.report(Model.deviceLabel(target) + " has no text messages", false, "The device has no text messages"); return }
    }
    // Contacts follows the tab to the device's own cards (the reader follows
    // the viewed device by itself); a device that keeps its contacts has
    // none to show, so its main page instead.
    if (contactsOpen) {
      if (hasCards(target) && leaveMessages !== true) resetContactsView()
      else closeContactsView()
    }
    // All apps follows the tab to the device's own apps; one whose screen
    // is not set up has none, so its main page instead.
    if (appsOpen) {
      if (appsSetUp(id) && leaveMessages !== true) { readAppsFor(String(id)); if (appsView) appsView.reset() }
      else closeAppsView()
    }
    var from = -1, to = -1
    for (var i = 0; i < tabDevices.length; i++) {
      if (device && tabDevices[i].id === device.id) from = i
      if (String(tabDevices[i].id) === String(id)) to = i
    }
    deviceDirection = to >= from ? 1 : -1
    if (!opened) { phone.view(id); return }
    pendingDevice = String(id)
    deviceSwap.restart()
  }
  function applyDevice() {
    if (!phone || pendingDevice === "") return
    editing = false
    phone.view(pendingDevice)
    phone.refreshPhotos(false)
    if (editOnArrival) { editOnArrival = false; startEditing() }
    pendingDevice = ""
    browsedName = ""
    replyingTo = ""
    replyFocused = false
    composing = false
    composerFocused = false
    notifIndex = 0
  }
  // A tab dropped at `to`: its device moves there among the tabs; devices
  // without a tab keep their places in the order.
  function dropTab(from, to) {
    if (from === to || from < 0 || !phone) return
    var tabIds = tabDevices.map(function(d) { return String(d.id) })
    var moved = tabIds.splice(from, 1)[0]
    tabIds.splice(to, 0, moved)
    var all = pairedDevices.map(function(d) { return String(d.id) })
    var next = [], t = 0
    for (var i = 0; i < all.length; i++) next.push(tabDevices.some(function(d) { return String(d.id) === all[i] }) ? tabIds[t++] : all[i])
    var entry = Model.withDeviceOrder(root.settings, snapshot, next)
    persistSettings({ deviceOrder: entry.deviceOrder, devices: entry.devices || {} })
  }
  // On a device's settings page, the tabs go to the other devices' pages.
  readonly property bool tabsOnSettings: showSettings && editingDevice && screenId === ""
  function tabAt(i) {
    if (i < 0 || i >= tabDevices.length) return
    if (tabsOnSettings) navAsk("replace", function() { openScope(String(tabDevices[i].id)) })
    else switchDevice(tabDevices[i].id)
  }
  function tabStep(delta) {
    var on = tabsOnSettings ? scopeDevice : device
    for (var i = 0; i < tabDevices.length; i++)
      if (on && tabDevices[i].id === on.id) { tabAt(Math.max(0, Math.min(tabDevices.length - 1, i + delta))); return }
  }

  // Unpair asks twice, in place: the button itself says "again to confirm"
  // (a toast floated over it and took the second click).
  function armOrUnpair(row) {
    if (!row || !row.paired || !phone) return
    if (unpairArmed === row.id) { unpairArmed = ""; unpairDisarm.stop(); phone.unpair(row.id); return }
    unpairArmed = row.id
    unpairDisarm.restart()
  }

  // Screen and apps turned off: no Screen shortcut.
  // KDE Connect away with the screen link here: only what works without it.
  readonly property bool screenOn: !device || screenOnFor(device.id)
  readonly property var shownShortcutOrder: Model.shortcutsShown(shortcutOrder, screenOn)
  readonly property var actions: Model.shortcutTiles(shownShortcutOrder, can)
    .filter(function(t) { return root.reachable || (Model.shortcutByKey(t.key).needs === "" && (t.key !== "screen" || root.screenHere)) })
  readonly property int actionColumns: Math.max(1, Math.min(4, actions.length))

  // What a section says about the viewed device's features
  // (Model.sectionNote): what one needs, where it shows, or that it stopped.
  readonly property var sectionNotes: {
    var rows = device ? featureRowsFor(device) : []
    return { notifications: Model.sectionNote(rows, "notifications"), apps: Model.sectionNote(rows, "apps"),
             messages: Model.sectionNote(rows, "messages"), contacts: Model.sectionNote(rows, "contacts") }
  }
  // Whether adb read the viewed device's contacts permission as given.
  readonly property bool contactsGranted: !!device && !!setupById[String(device.id)] && Model.permissionGranted(setupById[String(device.id)].items, "contacts")
  // The sections drawn under the header, in the chosen order: switched on
  // in Layout and with something in them (or something to say about it),
  // while the device is here.
  readonly property var drawnSections: {
    // Editing: every section, on or off, with something in it or not.
    if (editing) return Model.sectionsShown(Model.visibleSections(sectionOrder), screenOn)
    var s = []
    for (var i = 0; i < sectionOrder.length; i++) {
      var key = sectionOrder[i]
      // The Devices section is gone: tabs switch, the pairing card and
      // Settings' device list pair and unpair.
      if (key === "devices") continue
      else if (!reachable && !((screenHere || callsHere) && key === "actions") && !(screenHere && key === "apps")) continue
      else if (key === "actions" && showShortcuts && actions.length > 0) s.push(key)
      else if (key === "apps" && showApps && screenOn && (allApps.length > 0 || !!sectionNotes.apps)) s.push(key)
      else if (key === "media" && showMedia && players.length > 0) s.push(key)
      else if (key === "notifications" && showNotifications && (shownNotes.length > 0 || !!sectionNotes.notifications)) s.push(key)
      else if (key === "photos" && showPhotos && hasPhotos) s.push(key)
      else if (key === "received" && showReceived && received.length > 0) s.push(key)
    }
    return s
  }
  // A line between sections, never under the header.
  function separatedAbove(key) { return drawnSections.indexOf(key) > 0 }

  // Where the keyboard cursor can go, top to bottom.
  readonly property var sections: drawnSections


  // ---- Apps (#116): the device's apps, each in a window here. The list is
  //      read only for a device whose screen is set up (screen.json) ----
  readonly property var appList: phone && device ? phone.appsOf(String(device.id)) : null
  // Each with its window when it is open here (`open`, and where its sound
  // plays: the tile's badge, #129).
  readonly property var allApps: phone && appList && appList.apps && device && screenOnFor(device.id)
    ? Model.withWindows(appList.apps, phone.appWindowsOf(String(device.id)),
                        Object.assign({}, appList.sounds || {}, phone.windowSounds[String(device.id)] || {}), appSoundFor(device.id))
    : []
  readonly property var pinnedApps: profile.pinnedApps || []
  readonly property int appColumns: 5
  // The section: PINNED (every pinned app, wrapping), then RECENT (one row,
  // All apps last); `sectionApps` is the two in the keys' order, then All apps.
  readonly property var sectionRows: Model.appSectionRows(allApps, pinnedApps, appColumns)
  readonly property var sectionApps: sectionRows.pinned.concat(sectionRows.recent)
  // The rows the keys move through. All apps (index sectionApps.length)
  // ends PINNED's first row while there are pins, else RECENT.
  readonly property var appCursorRows: {
    var p = sectionRows.pinned.length, r = sectionRows.recent.length, all = p + r
    if (p === 0) return [Model.cursorRows([r], appColumns)[0] ? Model.cursorRows([r], appColumns)[0].concat([all]) : [all]]
    var rows = Model.cursorRows([p], appColumns)
    // All apps sits in the last column: the empty ones before it repeat
    // their left neighbour, so Down from it lands beneath it.
    if (p < appColumns) { while (rows[0].length < appColumns - 1) rows[0].push(rows[0][rows[0].length - 1]); rows[0].push(all) }
    else rows[rows.length - 1].push(all)
    var recent = Model.cursorRows([r], appColumns)
    for (var i = 0; i < recent.length; i++) rows.push(recent[i].map(function(k) { return k + p }))
    return rows
  }
  property int appIndex: 0
  // Folded: as many icons as fit beside the title, pinned first, then
  // recent; All apps always last. `appsFoldedWidth` is the room the row has.
  property real appsFoldedWidth: 0
  readonly property real foldedTile: Style.space(18) + Style.space(4) + Style.space(4)
  readonly property real foldedDivider: 1 + Style.space(4)
  // Room for icons once All apps has its place.
  readonly property real foldedSpace: Math.max(0, appsFoldedWidth - foldedTile)
  readonly property int foldedRoom: Math.floor(foldedSpace / foldedTile)
  readonly property int foldedPinned: Math.min(sectionRows.pinned.length, foldedRoom)
  // Recent ones only where the divider and a whole icon still fit after the
  // pinned; pinned that fill the row leave none, and no divider.
  readonly property int foldedRecent: Math.min(sectionRows.recent.length, Math.max(0, Math.floor(
    (foldedSpace - foldedPinned * foldedTile - (foldedPinned > 0 ? foldedDivider : 0)) / foldedTile)))
  // The keys' stops in the folded row, in its order (indexes as unfolded).
  readonly property var foldedStops: {
    var out = []
    for (var i = 0; i < foldedPinned; i++) out.push(i)
    for (var j = 0; j < foldedRecent; j++) out.push(sectionRows.pinned.length + j)
    out.push(sectionApps.length)
    return out
  }
  function appsSetUp(id) {
    if (!phone || !screenOnFor(id)) return false
    if (phone.demo) return true
    var kept = phone.screenKept[String(id)]
    return !!kept && !!kept.paired
  }
  function readAppsFor(id, refresh) { if (phone && showApps && appsSetUp(id)) phone.readApps(String(id), refresh === true) }
  function appSoundFor(id) {
    for (var i = 0; i < pairedDevices.length; i++)
      if (String(pairedDevices[i].id) === String(id)) return Model.resolveProfile(profilesRead, pairedDevices[i], i === 0).appSound
    return "here"
  }
  // Tiled, always the default; `pop` (Shift+Enter, Shift+click): as
  // Omarchy's pop-out instead.
  // Its sound: the app's own last choice; else it stays on the device,
  // quietly, while something else plays there (Model.appSound): scrcpy
  // would take the device's whole sound.
  function openApp(app, pop) {
    if (!phone || !device || !app) return
    guarded("section", "apps", function() { openAppNow(app, pop) })
  }
  function openAppNow(app, pop) {
    if (!phone || !device || !app) return
    var id = String(device.id)
    var st = phone.deviceStates[id] || {}
    phone.pressApp(id, app, Model.appSound(appSoundFor(id), st.playingApps || [], app.name, phone.rememberedSound(id, app.package)).sound, pop === true)
  }

  // ---- A window's sound (#129): the card over the panel, for an open
  //      app's window or the screen's; a choice opens it again in its place ----
  property var soundTarget: null          // { id, pkg, label, device: its name } while the card shows
  property int soundCursor: 0             // the keys' place among the three
  readonly property var soundCard: soundTarget && phone
    ? Model.windowSoundCard({ label: soundTarget.label },
                            phone.windowSoundOf(soundTarget.id, soundTarget.pkg || Model.SCREEN_SOUND)
                              || (soundTarget.pkg ? phone.rememberedSound(soundTarget.id, soundTarget.pkg) || appSoundFor(soundTarget.id)
                                                  : Model.screenSound(phone.rememberedSound(soundTarget.id, Model.SCREEN_SOUND))),
                            phone.windowStream && phone.windowStream.key === soundTarget.id + ":" + (soundTarget.pkg || Model.SCREEN_SOUND) ? phone.windowStream : null,
                            soundTarget.device, phone.screenOf(soundTarget.id))
    : null
  // Where the viewed device's open screen plays its sound now.
  readonly property string screenSoundNow: phone && device
    ? (phone.windowSoundOf(String(device.id), Model.SCREEN_SOUND) || Model.screenSound(phone.rememberedSound(String(device.id), Model.SCREEN_SOUND)))
    : "here"
  // `app` null: the screen's window.
  function openSoundCard(app) {
    if (!phone || !device) return
    var id = String(device.id)
    soundTarget = { id: id, pkg: app ? app.package : "", label: app ? app.name : "", device: Model.deviceLabel(device) }
    var sel = soundCard ? soundCard.options.findIndex(function(o) { return o.selected }) : 0
    soundCursor = Math.max(0, sel)
    phone.windowStream = null
    phone.readWindowStream(id, soundTarget.pkg, soundTarget.label)
    if (!phone.demo && phone.screenOf(id) === null) phone.readScreen(id)
  }
  function closeSoundCard() { soundTarget = null }
  // For checks (IPC soundInfo).
  function soundInfo() {
    var c = soundCard
    return JSON.stringify({ open: !!soundTarget, target: soundTarget, cursor: soundCursor,
                            options: c ? c.options.map(function(o) { return o.key + (o.selected ? "*" : "") + (o.enabled ? "" : "(" + o.hint + ")") }) : [],
                            line: c ? c.line : "", volume: c ? c.volume : false, level: c ? c.level : 0, muted: c ? c.muted : false,
                            output: c ? c.output : "", screen: screenSoundNow })
  }
  function chooseSound(key) {
    if (!soundTarget || !soundCard) return
    var o = soundCard.options.filter(function(x) { return x.key === key })[0]
    if (!o || !o.enabled) return
    if (o.selected) return
    var t = soundTarget
    phone.setWindowSound(t.id, t.pkg, t.label, key)
    // It opens again with it: the card goes, the toast says where it plays.
    closeSoundCard()
  }
  function soundVolume(level) {
    if (soundTarget && phone) phone.readWindowStream(soundTarget.id, soundTarget.pkg, soundTarget.label, { level: level })
  }
  function soundMute() {
    if (soundTarget && phone) phone.readWindowStream(soundTarget.id, soundTarget.pkg, soundTarget.label, { mute: "toggle" })
  }
  // The key `v` on an open app's tile, or on the Screen shortcut while its
  // window is open: its sound card.
  function soundKey() {
    if (!mainView || !cursorActive || !device) return false
    if (focusSection === "apps") {
      var app = sectionApps[appIndex]
      if (app && app.open) { openSoundCard(app); return true }
    }
    if (focusSection === "actions") {
      var a = actions[actionIndex]
      if (a && a.key === "screen" && actionOn("screen")) { openSoundCard(null); return true }
    }
    return false
  }
  // The app a notification opens in a window here, or null. Before the
  // device's screen is set up, its package from the notification and the
  // name it came with: Open sets the screen up the first time, then opens
  // it (docs/design/setup.md: setup at first use).
  function notificationApp(note) {
    var app = Model.appForNotification(note, allApps)
    if (app || !device) return app
    var id = String(device.id)
    if (!screenOnFor(id) || appsSetUp(id)) return null
    var pkg = Model.notificationPackage(note)
    if (!pkg || pkg === "android" || pkg === "com.android.systemui") return null
    return { package: pkg, name: String(note.app || pkg), firstUse: true }
  }
  function appWorking(app) { return !!phone && !!device && !!app && phone.isBusy("screen:" + device.id + ":" + app.package) }
  function forgetApp(app) {
    if (phone && device && app) phone.forgetApp(String(device.id), app.package)
  }
  // Places are among the pinned apps shown (this device's).
  function pinAppAt(app, at) {
    if (!app) return
    persistProfile({ pinnedApps: Model.pinAppAt(pinnedApps, app.package, at, sectionRows.pinned.map(function(x) { return x.package })) })
  }
  // A pinned app moved to another place (a drop, or Shift+H / Shift+L).
  function movePinned(a, b) {
    var list = sectionRows.pinned.map(function(x) { return x.package })
    if (a < 0 || a >= list.length) return
    persistProfile({ pinnedApps: Model.pinAppAt(pinnedApps, list[a], b, list) })
  }
  function pinApp(app, on) {
    if (!app) return
    persistProfile({ pinnedApps: Model.pinApp(pinnedApps, app.package, on) })
  }
  function openAppsView() {
    if (!device) return
    editing = false
    settingsOpen = false
    messagesOpen = false
    contactsOpen = false
    replyingTo = ""
    composing = false
    appsOpen = true
    if (appsView) appsView.reset()
    readAppsFor(String(device.id))
  }
  // For checks (IPC navInfo): the stack, the way back, Home.
  function jumpButtons() {
    var mj = messagesView ? messagesView.jumps : {}, cj = contactsView ? contactsView.jumps : {}
    return { page: pageJump, threads: mj.threads || null, conversation: mj.conversation || null, contacts: cj.contacts || null }
  }

  function navInfo() {
    return JSON.stringify({ base: navBase, stack: nav.map(function(e) { return e.key }), depth: nav.length, home: homeVisible,
                            back: backVisible, tip: backTip, target: targetPage, shown: shownPage })
  }
  // For checks (IPC appsInfo): the section, the page, the cursor.
  function appsInfo() {
    return JSON.stringify({ open: appsOpen, count: allApps.length, state: appList ? appList.state : "",
                            section: sectionApps.map(function(a) { return a.name }), pinned: pinnedApps,
                            cursor: appsOpen && appsView ? (appsView.stops[appsView.cursor] || {}).name || "" : (focusSection === "apps" ? appIndex : -1),
                            shown: appsView ? appsView.page.all.length : 0,
                            sound: device ? appSoundFor(String(device.id)) : "",
                            folded: { width: Math.round(appsFoldedWidth), room: foldedRoom, pinned: foldedPinned, recent: foldedRecent } })
  }
  // The header's button: back from a page, else Settings (its status says
  // what needs the user).
  function headerButton() {
    if (mainView) openSettings()
    else navBack()
  }
  function closeAppsView() {
    appsOpen = false
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // ---- Contacts: the device's cards, a page of its own ----
  // `id` opens that card at once (a notification's number, IPC); without
  // one, the card last open for this device comes back (lastContacts).
  // Nothing here focuses the search: a scripted open would send the next
  // keystrokes into a text field (AGENTS.md).
  function openContactsView(id) {
    if (device && can.contacts !== true) {
      if (phone) phone.report(Model.deviceLabel(device) + " does not share its contacts", false, "The device does not share its contacts")
      return
    }
    replyingTo = ""
    replyFocused = false
    composing = false
    composerFocused = false
    editing = false
    settingsOpen = false
    messagesOpen = false
    appsOpen = false
    contactsOpen = true
    resetContactsView()
    if (contacts) {
      // Reads the cards already on disk, at most every CONTACTS_READ_MS;
      // only the user's own Refresh asks the device again.
      contacts.opened()
      if (id !== undefined && String(id) !== "") {
        contacts.openContact(String(id))
        if (contactsView) contactsView.landOn(String(id))
      }
      else restoreContact()
    }
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // The page as it opens every time: the keys on the list, no search, no
  // cursor (the viewed device changing starts it the same way).
  function resetContactsView() {
    if (!contactsView) return
    contactsView.pane = "list"
    contactsView.setSearch("")
    contactsView.cursorActive = false
    contactsView.rowCursor = 0
    contactsView.detailCursor = 0
  }

  function closeContactsView() {
    contactsOpen = false
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // For checks (IPC contactsInfo): what the page holds and where its keys are.
  function contactsInfo() {
    var c = root.contacts
    if (!c) return "{}"
    var rev = c.revision
    return JSON.stringify({ open: contactsOpen, ready: c.ready, state: c.listState, cards: c.cards.length,
                            rows: c.rows.count, reading: c.reading, syncing: c.syncing, error: c.lastError,
                            app: c.appName, card: c.openId !== "", details: c.details.count,
                            pane: contactsView ? contactsView.pane : "", cursor: contactsView && contactsView.cursorActive ? contactsView.rowCursor : -1,
                            searching: contactsView ? contactsView.searchText !== "" : false,
                            searchFocused: contactsView ? contactsView.searchFocused : false,
                            openId: c.openId, rowCursor: contactsView ? contactsView.rowCursor : -1,
                            thread: contactsView ? contactsView.thread.tid : -1, recent: contactsView ? contactsView.recent.length : 0 })
  }

  // A shortcut that is on: the Screen, while its window is open.
  function actionOn(key) {
    return key === "screen" && !!phone && !!device && phone.screenIsOpen(String(device.id))
  }

  // A shortcut, asking to fix first what stopped behind it.
  // Only the user's click or Enter passes typeHere, which focuses the Send text field.
  function runAction(key, typeHere) {
    if (!phone) return
    guarded("shortcut", key, function() { runActionNow(key, typeHere) })
  }
  function runActionNow(key, typeHere) {
    if (!phone) return
    if (key === "ring") phone.ring()
    else if (key === "share") phone.sendFiles()
    else if (key === "clipboard") phone.sendClipboard()
    else if (key === "text") toggleComposer(typeHere === true)
    else if (key === "ping") phone.ping()
    else if (key === "playPause") phone.mediaAction("PlayPause")
    else if (key === "messages") root.openMessagesView(-1)
    else if (key === "contacts") root.openContactsView()
    else if (key === "kdeconnect") { phone.openKdeConnect(); root.close() }
    else if (key === "screen" && device && phone.screenIsOpen(String(device.id))) {
      // Its screen is open: brought forward with the keyboard, at once.
      close()
      Qt.callLater(function() { root.phone.focusScreen(String(root.device.id)) })
    }
    else if (key === "screen" && device) {
      if (screenDockedFor(String(device.id))) startScreenOpening(device)
      else phone.pressScreen(String(device.id), false, null, screenFitFor(String(device.id)), screenStretchFor(String(device.id)))
    }
  }

  // ---- Settings ----

  // Same shape as the calendar plugin: merge into this widget's shell.json
  // entry, apply locally at once, and let the shell write the file (which
  // then reaches the bars on every other monitor).
  function persistSettings(values) {
    var entry = { id: root.moduleName }
    for (var existing in root.settings) if (existing !== "id") entry[existing] = root.settings[existing]
    for (var key in values) entry[key] = values[key]
    root.settings = entry
    if (root.hostWidget && "settings" in root.hostWidget) root.hostWidget.settings = entry
    // A demo is a preview: its layout lives in memory and never reaches shell.json.
    if (phone && phone.demo) return
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function")
      root.bar.shell.updateEntryInline(root.moduleName, entry)
  }

  function toggleLayout(key) {
    var values = {}
    values[key] = !Model.layoutFlag(editProfile[key])
    persistScoped(values)
  }

  function toggleShortcutKey(key) { persistScoped({ shortcuts: Model.toggleShortcut(editProfile.shortcuts, key) }) }

  function moveShortcutKey(key, delta) {
    persistScoped({ shortcuts: Model.moveShortcut(editProfile.shortcuts, key, delta) })
    // Keep the cursor on the row that moved.
    Qt.callLater(function() {
      for (var i = 0; i < settingsRows.length; i++)
        if (settingsRows[i].kind === "shortcut" && settingsRows[i].key === key) { settingsIndex = i; return }
    })
  }

  function moveSectionKey(section, delta) {
    // The order as shown (the Devices section is not on the page any more).
    persistScoped({ sectionOrder: Model.moveShortcut(Model.visibleSections(editProfile.sectionOrder), section, delta) })
    // Keep the cursor on the row that moved.
    Qt.callLater(function() {
      for (var i = 0; i < settingsRows.length; i++)
        if (settingsRows[i].kind === "layout" && settingsRows[i].section === section) { settingsIndex = i; return }
    })
  }

  function moveBarIndicator(key, delta) {
    persistScoped({ barIndicators: Model.moveShortcut(editProfile.barIndicators, key, delta) })
    // Keep the cursor on the row that moved.
    Qt.callLater(function() {
      for (var i = 0; i < settingsRows.length; i++)
        if (settingsRows[i].kind === "bar" && settingsRows[i].key === key) { settingsIndex = i; return }
    })
  }

  function resetShortcuts() { persistScoped({ shortcuts: Model.DEFAULT_SHORTCUTS.slice() }) }

  // A settings row under a folded section is not there to land on.
  function settingsRowShown(i) {
    var row = settingsRows[i]
    if (!row) return false
    if (row.kind === "layout") return !isCollapsed("layout")
    if (row.kind === "shortcut") return !isCollapsed("shortcuts")
    if (row.kind === "bar" || row.kind === "barFlag") return !isCollapsed("bar")
    // My devices folds at root only; Add a device lists its rows unfolded.
    if (settingsScope === "root" && ["device", "request", "addDevice"].indexOf(row.kind) >= 0) return !isCollapsed("devicesList")
    if (["nickname", "icon", "barPlace", "showInPanel"].indexOf(row.kind) >= 0) return !isCollapsed("identity")
    if (row.kind === "feature") return !isCollapsed("features")
    return true
  }
  function nextSettingsRow(from, dy) {
    var i = from
    for (var step = 0; step < settingsRows.length; step++) {
      i += dy
      if (i < 0 || i >= settingsRows.length) return from
      if (settingsRowShown(i)) return i
    }
    return from
  }

  // Only the user's click or Enter passes typeHere, which focuses a text field on the row.
  function activateSetting(index, typeHere) {
    var row = settingsRows[index]
    if (!row) return
    settingsIndex = index
    if (row.kind === "layout") toggleLayout(row.key)
    else if (row.kind === "shortcut") toggleShortcutKey(row.key)
    else if (row.kind === "bar") persistScoped({ barIndicators: Model.toggleBarIndicator(editProfile.barIndicators, row.key) })
    else if (row.kind === "barFlag") { var flag = {}; flag[row.key] = !editProfile[row.key]; persistScoped(flag) }
    else if (row.kind === "reset") resetShortcuts()
    else if (row.kind === "device") openScope(row.id)
    else if (row.kind === "defaults") openScope("defaults")
    else if (row.kind === "request" && phone) phone.acceptPairing(row.id)
    else if (row.kind === "available" && phone && !row.waiting) pairWithHere(row.id)
    else if (row.kind === "nickname") { if (settingsView && typeHere === true) settingsView.editNickname() }
    else if (row.kind === "icon") iconPicking = !iconPicking
    else if (row.kind === "barPlace") cycleBarPlace()
    else if (row.kind === "showInPanel") setIdentity({ showInPanel: !scopeProfile.showInPanel })
    else if (row.kind === "resetGroup") resetGroup(row.key)
    else if (row.kind === "editPage" && scopeDevice) { phone.view(scopeDevice.id); settingsOpen = false; Qt.callLater(startEditing) }
    else if (row.kind === "unpair" && scopeDevice) armOrUnpair({ id: String(scopeDevice.id), name: Model.deviceLabel(scopeDevice), paired: true })
    else if (row.kind === "connection" || row.kind === "addDevice") openScope(row.kind)
    else if (row.kind === "keys") toggleKeys()
    else if (row.kind === "check" && phone && row.fix !== "" && !row.ok) fixRequested(row.fix)
    else if (row.kind === "screenAction") screenAction(row.key)
    else if (row.kind === "reachAction") reachAction(row.key, row.address, typeHere)
    // What it shares: Enter flips its switch, as a click on it would.
    else if (row.kind === "feature" && row.switchable) featureSwitch(row, row.shown === false)
    else if (row.kind === "ready") getReady()
    else if (row.kind === "problem") openScope(row.opens ? row.opens : row.where === "computer" ? "connection" : row.where)
  }

  // `fresh`: not back to the conversation left open (the caller picks one).
  // `uid`: the message to land on (a contact's recent text), else its newest.
  function openMessagesView(threadId, typeHere, fresh, uid) {
    // A tablet without a SIM (or a computer) has no text messages.
    if (device && can.sms !== true) {
      if (phone) phone.report(Model.deviceLabel(device) + " has no text messages", false, "The device has no text messages")
      return
    }
    replyingTo = ""
    replyFocused = false
    composing = false
    composerFocused = false
    editing = false
    settingsOpen = false
    appsOpen = false
    contactsOpen = false
    messagesOpen = true
    // The cards name the open conversation's person (its contact button):
    // the ones on disk, read once, never asked of the device.
    if (contacts && hasCards(device)) contacts.start()
    if (sms) {
      sms.start()
      if (threadId !== undefined && threadId >= 0) sms.openThread(threadId)
      // Demo conversations are made up: the real last conversation is not
      // among them.
      else if (fresh !== true && device && !(phone && phone.demo) && lastThreads[device.id] !== undefined && sms.openThreadId < 0) {
        // Back to the conversation left open; the composer stays unfocused.
        // In view, not marked: it is where the user was.
        var last = lastThreads[device.id]
        Qt.callLater(function() { if (messagesView) { messagesView.openThread(last, false); messagesView.landOn(last, -1, false) } })
      }
    }
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() {
      if (threadId !== undefined && threadId >= 0 && messagesView) {
        messagesView.openThread(threadId, typeHere === true)
        messagesView.landOn(threadId, uid)
      }
      else keyCatcher.forceActiveFocus()
    })
  }

  function closeMessagesView() {
    messagesOpen = false
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // Notifications opened to their full text, by id. Memory only: they go
  // away with the notification.
  property var expandedNotes: ({})
  function toggleExpanded(n) {
    if (!n) return
    var next = Object.assign({}, expandedNotes)
    if (next[n.id]) delete next[n.id]
    else next[n.id] = true
    expandedNotes = next
  }

  // A group opens to every notification in it, or folds back to the newest
  // (#435). The cursor never stays on a row that folded away.
  function groupOf(key) { return notifGroups.filter(function(x) { return x.key === key })[0] || null }
  function groupBase(key) {
    for (var i = 0; i < notifGroups.length; i++) if (notifGroups[i].key === key) return notifBases[i]
    return -1
  }
  function setGroupOpen(key, open) {
    var g = groupOf(key)
    if (!g || g.count < 2 || (openGroups[key] === true) === open) return
    if (!open) {
      var base = groupBase(key)
      if (notifIndex > base + 1 && notifIndex <= base + g.count) notifIndex = base + 1
    }
    var next = Object.assign({}, openGroups)
    if (open) next[key] = true
    else delete next[key]
    openGroups = next
    ensureCursor()
  }
  function toggleGroup(key) { setGroupOpen(key, openGroups[key] !== true) }
  // Where a notification stands among the rows, or -1 (folded away).
  function rowOfNote(id) {
    for (var i = 0; i < notifRows.length; i++) if (notifRows[i].note && String(notifRows[i].note.id) === String(id)) return i
    return -1
  }
  // The notification the cursor is on; a group's header is not one.
  readonly property var cursorNote: notifRows[notifIndex] ? notifRows[notifIndex].note : null

  // A text-message notification opens its conversation; with no thread to
  // match, the messages view opens on the list, searched for who sent it,
  // with no conversation open (never the one left open before).
  function openNotificationConversation(n) {
    if (!n) return
    var tid = threadForNotification(n)
    if (tid >= 0) { openMessagesView(tid, true); return }
    if (sms) sms.closeThread()
    openMessagesView(-1, false, true)
    Qt.callLater(function() { if (messagesView) messagesView.setSearch(Model.notificationTitle(n)) })
  }

  // The conversation on screen is read: its text notifications go, by the
  // phone's own Mark as read when KDE Connect lists it, else a dismiss (the
  // phone drops the notification either way). One try for each notification,
  // so one the phone keeps is not asked again at every change. The threads
  // may load after the conversation opens, so a new thread list asks again.
  property var clearedNotes: ({})
  readonly property int readThreadId: opened && messagesOpen && sms && sms.openThreadId >= 0 ? sms.openThreadId : -1
  function clearReadNotifications() {
    if (readThreadId < 0 || !phone) return
    var list = notifications
    for (var i = 0; i < list.length; i++) {
      var n = list[i]
      if (clearedNotes[n.id] === true || threadForNotification(n) !== readThreadId) continue
      var how = Model.readClearing(n)
      if (!how) continue
      clearedNotes[n.id] = true
      if (how.action !== "") phone.notificationAction(n, how.action)
      else phone.dismiss(n)
    }
  }
  onReadThreadIdChanged: clearReadNotifications()
  Connections { target: root.sms; function onModelRevisionChanged() { root.clearReadNotifications() } }

  function isTextNotification(n) {
    return !!n && (Model.isMessagingApp(n.app) || threadForNotification(n) >= 0)
  }

  // An action pressed or a reply sent on a text-message notification from
  // the panel means the message was seen here: its conversation stops
  // counting as unread at once. The phone's own read state follows a moment
  // later (after its app writes it), or never on a KDE Connect that ignores
  // read changes to messages it already has. Only SMS apps: another
  // messenger's sender can share a name with an SMS conversation.
  function markNotificationSeen(n) {
    if (!n || !sms || !Model.isMessagingApp(n.app)) return
    var tid = threadForNotification(n)
    if (tid >= 0) sms.markSeen(tid)
  }

  // A sign-in code on a notification (Model.notificationCode): its own text,
  // else the newest text message when Android hid the notification. The
  // copy goes through Clipboard, never on a command line.
  function noteCode(n) {
    if (!n) return ""
    var rev = sms ? sms.modelRevision : 0
    var rows = []
    if (sms) for (var i = 0; i < sms.threads.count; i++) rows.push(sms.threads.get(i))
    return Model.notificationCode(n, rows)
  }
  function copyCode(n) {
    var code = noteCode(n)
    if (code === "") return
    Clipboard.copySecret(code, function() { if (phone) phone.report("Code copied", false) })
  }
  // A hidden text notification's code is in the conversations: they are read
  // once one shows, as opening Messages would.
  readonly property bool hiddenTextShown: !!sms && notifications.some(function(n) { return Model.isMessagingApp(n.app) && Model.isHiddenContent(n) })
  onHiddenTextShownChanged: if (hiddenTextShown) sms.start()
  Component.onCompleted: if (hiddenTextShown) sms.start()

  function threadForNotification(n) {
    if (!sms || !n) return -1
    var rev = sms.modelRevision
    var rows = []
    for (var i = 0; i < sms.threads.count; i++) rows.push(sms.threads.get(i))
    return Model.threadForNotification(n, rows)
  }

  function openSettings() {
    editing = false
    messagesOpen = false
    contactsOpen = false
    appsOpen = false
    replyingTo = ""
    replyFocused = false
    composing = false
    composerFocused = false
    settingsOpen = true
    settingsIndex = 0
    // One device: Settings is its page (no list of one).
    targetScope = settingsHome("root")
    iconPicking = false
    readAllFeatures()
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function closeSettings() {
    settingsOpen = false
    if (panelFlick) panelFlick.contentY = 0
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function mediaKey(i) { return i === 0 ? "Previous" : (i === 2 ? "Next" : "PlayPause") }

  // The slider shows where it was left, not where the phone rounded it to.
  // The phone's media volume has coarse steps (15 on many phones) and reports
  // the level rounded down to a whole percent, so after every drag the knob
  // jumped. `volumeWish` is the level set here; it stays on screen while the
  // phone's report is just the step it snapped to. Any later report the phone
  // makes on its own (its buttons, another app) drops the wish and shows it.
  readonly property real reportedVolume: volumePlayer ? volumePlayer.volume : 0
  property real volumeWish: -1
  property bool volumeAwaiting: false
  property real volumeSnapped: -1
  readonly property real shownVolume: volumeWish >= 0 ? volumeWish : reportedVolume

  function setVolumeWish(v) {
    if (!phone || !volumePlayer) return
    v = Math.max(0, Math.min(1, v))
    volumeWish = v
    volumeSnapped = reportedVolume
    volumeAwaiting = true
    volumeAwait.restart()
    phone.setVolume(v)
  }

  onReportedVolumeChanged: {
    if (volumeWish < 0) return
    if (volumeAwaiting) {
      // The answer to our set comes in twice: KDE Connect echoes the value
      // sent, then the phone reports the step it snapped to. Everything in
      // the window is the answer. Keep the wish unless the phone lands more
      // than a step away (a volume limit on the phone).
      volumeSnapped = reportedVolume
      if (Math.abs(reportedVolume - volumeWish) > 0.08) volumeWish = -1
      return
    }
    if (Math.abs(reportedVolume - volumeSnapped) > 0.001) volumeWish = -1
  }

  // The answer window. After it, a change is the phone's own.
  Timer {
    id: volumeAwait
    interval: 2500
    onTriggered: { root.volumeAwaiting = false; root.volumeSnapped = root.reportedVolume }
  }

  // Mute remembers the level it came from, so unmute puts it back.
  property real volumeBeforeMute: 0.5
  function toggleMute() {
    if (!phone || !volumePlayer) return
    if (shownVolume > 0.001) { volumeBeforeMute = shownVolume; setVolumeWish(0) }
    else setVolumeWish(volumeBeforeMute > 0.001 ? volumeBeforeMute : 0.5)
  }

  function nudgeVolume(delta) {
    if (phone && volumePlayer) setVolumeWish(Math.round((shownVolume + delta) * 20) / 20)
  }

  function nudgePosition(seconds) {
    var p = shownPlayerObject
    if (phone && p && p.positionSupported) phone.seek(p, p.position + seconds)
  }

  // Only the user's click, Enter or r opens the reply field focused
  // (typeHere); scripted, it opens unfocused.
  property bool replyTypeHere: false
  function openReply(n, typeHere) {
    if (!n || !n.replyId) return
    replyTypeHere = typeHere === true
    replyingTo = n.id
  }

  // Only the user's click or Enter on the Send text tile opens it focused;
  // scripted, it opens unfocused.
  function toggleComposer(typeHere) {
    if (composing) { closeComposer(); return }
    composing = true
    if (typeHere === true) Qt.callLater(function() { if (composing) composerField.forceActiveFocus() })
  }

  function closeComposer() {
    composing = false
    composerFocused = false
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function sendComposed(asPing) {
    var t = composerField.text
    if (!phone || t.trim() === "") return
    if (asPing) phone.ping(t)
    else phone.sendText(t)
    composerField.text = ""
    closeComposer()
  }

  function closeReply() {
    replyingTo = ""
    replyFocused = false
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function ensureCursor() {
    var s = sections
    if (s.length === 0) return
    if (s.indexOf(focusSection) < 0) focusSection = s[0]
    if (notifIndex >= notifRows.length) notifIndex = Math.max(0, notifRows.length - 1)
    if (photoIndex >= photos.length) photoIndex = Math.max(0, photos.length - 1)
    if (receivedIndex >= received.length) receivedIndex = Math.max(0, received.length - 1)
    if (appIndex > sectionApps.length) appIndex = sectionApps.length
  }

  function moveCursor(dx, dy) {
    ensureCursor()
    var s = sections
    if (s.length === 0) return
    if (dx !== 0) {
      if (focusSection === "actions") actionIndex = Math.max(0, Math.min(actions.length - 1, actionIndex + dx))
      else if (focusSection === "media") showPlayer(shownPlayer + dx)
      else if (focusSection === "photos") photoIndex = Math.max(0, Math.min(photos.length - 1, photoIndex + dx))
      // Folded: one row of icons, the apps alone.
      else if (focusSection === "apps" && isCollapsed("apps")) {
        var at = foldedStops.indexOf(appIndex)
        appIndex = foldedStops[Math.max(0, Math.min(foldedStops.length - 1, (at < 0 ? 0 : at) + dx))]
      }
      else if (focusSection === "apps") appIndex = Math.max(0, Model.cursorStep(appCursorRows, appIndex, dx, 0))
      // Notifications: right opens the group under the cursor, left folds it
      // and lands on its header.
      else if (focusSection === "notifications" && !isCollapsed("notifications") && notifRows[notifIndex]) {
        var gr = notifRows[notifIndex]
        var gg = groupOf(gr.group)
        if (gg && gg.count > 1) {
          if (dx > 0) setGroupOpen(gr.group, true)
          else { var gb = groupBase(gr.group); setGroupOpen(gr.group, false); notifIndex = gb; scrollToCursor() }
        }
      }
      return
    }
    // Apps: PINNED rows, then RECENT, before leaving the section.
    if (focusSection === "apps" && !isCollapsed("apps")) {
      var t = Model.cursorStep(appCursorRows, appIndex, 0, dy)
      if (t >= 0) { appIndex = t; return }
    }
    // Photos are a grid of four; j/k walk its rows before leaving it.
    if (focusSection === "photos" && !isCollapsed("photos")) {
      var down = photoIndex + dy * photoColumns
      if (down >= 0 && down < photos.length) { photoIndex = down; return }
    }
    if (focusSection === "received" && !isCollapsed("received")) {
      var step = receivedIndex + dy
      if (step >= 0 && step < received.length) { receivedIndex = step; return }
    }
    // The shortcuts are a grid: j/k walk its rows before leaving it. Folded,
    // they are one row of icons in the header.
    if (focusSection === "actions" && !isCollapsed("actions")) {
      var below = actionIndex + dy * actionColumns
      if (below >= 0 && below < actions.length) { actionIndex = below; return }
      if (dy > 0 && Math.floor(actionIndex / actionColumns) < Math.floor((actions.length - 1) / actionColumns)) {
        actionIndex = actions.length - 1
        return
      }
    }
    if (focusSection === "notifications" && !isCollapsed("notifications")) {
      var next = notifIndex + dy
      if (next >= 0 && next < notifRows.length) { notifIndex = next; scrollToCursor(); return }
      if (next >= notifRows.length) return
    }
    var at = s.indexOf(focusSection) + dy
    if (at < 0 || at >= s.length) return
    focusSection = s[at]
    if (focusSection === "notifications") notifIndex = dy > 0 ? 0 : Math.max(0, notifRows.length - 1)
    if (focusSection === "photos") photoIndex = dy > 0 ? 0 : Math.max(0, photos.length - 1)
    if (focusSection === "received") receivedIndex = dy > 0 ? 0 : Math.max(0, received.length - 1)
    scrollToCursor()
  }

  // `pop`: Shift+Enter (an app opens as Omarchy's pop-out).
  function activateCursor(pop) {
    ensureCursor()
    // Editing: Enter shows or hides the section under the cursor.
    if (editing) { toggleSectionShown(focusSection); return }
    // A folded section opens on Enter; its content is not there to act on.
    // Folded Apps keeps its icons (as Shortcuts): Enter opens the one under the cursor.
    if ((focusSection === "media" || focusSection === "notifications" || focusSection === "photos" || focusSection === "received") && isCollapsed(focusSection)) {
      toggleCollapsed(focusSection)
      return
    }
    if (focusSection === "actions") {
      var a = actions[actionIndex]
      if (a && a.enabled) runAction(a.key, true)
    } else if (focusSection === "media") {
      var shownCard = cardRepeater.itemAt(shownPlayer)
      if (shownCard) shownCard.togglePlaying()
    } else if (focusSection === "notifications") {
      var cur = notifRows[notifIndex]
      if (cur && cur.kind === "header") toggleGroup(cur.group)
      else if (cur) openReply(cur.note, true)
    } else if (focusSection === "apps") {
      if (appIndex < sectionApps.length) openApp(sectionApps[appIndex], pop === true)
      else openAppsView()
    } else if (focusSection === "photos") {
      openPhoto(photos[photoIndex])
    } else if (focusSection === "received") {
      openReceived(received[receivedIndex])
    }
  }

  // The page keeps the cursor in sight, gliding there at the panel's pace:
  // whatever holds it (the glide's item), on the main page or in Settings.
  function followCursor() {
    var item = cursorGlide ? cursorGlide.target : null
    if (!item || !panelFlick || !item.visible) return
    var y = item.mapToItem(panelFlick.contentItem, 0, 0).y
    var margin = Style.space(6)
    var maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
    var to = panelFlick.contentY
    if (y < panelFlick.contentY + margin) to = Math.max(0, y - margin)
    else if (y + item.height > panelFlick.contentY + panelFlick.height - margin)
      to = Math.min(maxY, y + item.height + margin - panelFlick.height)
    glidePage(to)
  }
  function scrollToCursor() { Qt.callLater(followCursor) }
  // PgUp/PgDn on the main page and in Settings: a screen at a time.
  function pageBy(pages) {
    if (!panelFlick) return
    var maxY = Math.max(0, panelFlick.contentHeight - panelFlick.height)
    var base = pageGlide.running ? pageGlide.to : panelFlick.contentY
    glidePage(Math.max(0, Math.min(maxY, base - pages * panelFlick.height * 0.85)))
  }
  function glidePage(to) {
    pageGlide.stop()
    if (Math.abs(to - panelFlick.contentY) < 0.5) return
    pageGlide.from = panelFlick.contentY
    pageGlide.to = to
    pageGlide.start()
  }
  NumberAnimation { id: pageGlide; target: panelFlick; property: "contentY"; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }

  // Middle click on the bar pill: straight to messages.
  function openMessagesFromHotkey() {
    openFromHotkey()
    navAsk("fresh", function() { openMessagesView(-1) })
    snapPage()
  }

  function onOpened() {
    editing = false
    pageMenuOpen = false
    // Opened again soon after closing: back where it was (Model.placeToResume).
    var resume = Model.placeToResume(leftPlace, Date.now(), { openingScope: openingScope, requested: phone ? phone.requestedId : "" })
    leftPlace = null
    // The device asked for (a chip, IPC), else the first connected one;
    // resuming, the one it was on.
    if (phone) phone.viewOnOpen()
    if (phone && resume && resume.device !== "" && phone.findDevice(resume.device)) phone.view(resume.device)
    // A paired device that is away is looked for once (Service.searchIfAway).
    if (phone) phone.searchIfAway()
    deviceSwap.stop()
    pendingDevice = ""
    // Positions are kept current while closed (Service), but re-read now too,
    // so the seek bar is already where it belongs when the panel shows.
    if (phone) phone.refreshPositions()
    // The newest photos, asked for when the panel opens (Service.refreshPhotos).
    if (phone) phone.refreshPhotos(false)
    cursorActive = false
    browsedName = ""
    awayWhy = false
    // Back works through the stack the panel was left with; else the base is
    // the main page, or the first run's card.
    navBase = openingScope !== "" ? "settings/" + openingScope : "main"
    nav = resume && resume.nav && openingScope === "" ? resume.nav : []
    navBaseView = ({ y: 0 })
    settingsOpen = false
    messagesOpen = false
    contactsOpen = false
    appsOpen = false
    if (device) readAppsFor(String(device.id))
    readAllFeatures()
    resolvePendingFeatures()
    // Nothing paired, or KDE Connect missing or down: straight to Add a
    // device, or the first run's card.
    if (openingScope !== "") { settingsOpen = true; targetScope = openingScope; settingsIndex = 0 }
    else if (resume && resume.settingsOpen) { settingsOpen = true; targetScope = settingsHome(resume.scope); settingsIndex = 0 }
    else if (resume && resume.messagesOpen) openMessagesView(-1)
    else if (resume && resume.contactsOpen) openContactsView()
    else if (resume && resume.appsOpen) openAppsView()
    snapPage()
    // The stack ends in the page shown (a page the device no longer offers
    // opens as the base, or alone).
    if (Model.navTopKey(nav, navBase) !== targetPage) nav = targetPage === navBase ? [] : [{ key: targetPage }]
    navPruneBelow()
    replyingTo = ""
    replyFocused = false
    composing = false
    composerFocused = false
    if (panelFlick) panelFlick.contentY = 0
    // Back to where the page was scrolled, once it is laid out.
    if (resume && resume.y > 0 && !messagesOpen) Qt.callLater(function() { if (panelFlick) panelFlick.contentY = Math.min(resume.y, Math.max(0, panelFlick.contentHeight - panelFlick.height)) })
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function open() { openedFromHotkey = false; root.controller.show(); root.onOpened() }
  function openFromHotkey() { openedFromHotkey = true; root.controller.show(); root.onOpened() }
  function close() { root.controller.hide() }
  function toggle() { if (root.opened) root.close(); else root.open() }

  function switchPanel(direction) {
    if (bar && typeof bar.switchPanelFrom === "function")
      return bar.switchPanelFrom(root.barIdentity, direction)
    return false
  }



  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.openFromHotkey() }
    function close(): void { root.close() }
    function show(): void { root.openFromHotkey() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function ring(): string { if (root.phone) root.phone.ring(); return "ok" }
    function sendFiles(): string { if (root.phone) root.phone.sendFiles(); return "ok" }
    function sendClipboard(): string { if (root.phone) root.phone.sendClipboard(); return "ok" }
    function messages(): string { var was = root.opened; if (!was) root.openFromHotkey(); root.navAsk("fresh", function() { root.openMessagesView(-1) }); if (!was) root.snapPage(); return "ok" }
    // Scripted: opens the thread but never focuses the composer. A scripted
    // open starts the navigation stack: Back goes to the main page.
    function openThread(tid: int): string { var was = root.opened; if (!was) root.openFromHotkey(); root.navAsk("fresh", function() { root.openMessagesView(tid, false) }); if (!was) root.snapPage(); return "ok" }
    // Scripted: opens the page (on the card last open, or the one named) but
    // never focuses the search.
    function contacts(): string { var was = root.opened; if (!was) root.openFromHotkey(); root.navAsk("fresh", function() { root.openContactsView() }); if (!was) root.snapPage(); return "ok" }
    function openContact(id: string): string { var was = root.opened; if (!was) root.openFromHotkey(); root.navAsk("fresh", function() { root.openContactsView(id) }); if (!was) root.snapPage(); return "ok" }
    function contactsInfo(): string { return root.contactsInfo() }
    function forgetLastContact(): string { root.lastContacts = ({}); return "ok" }
    // The navigation stack as page keys, for checks: the base, the pages above
    // it, whether Home shows, and where the back arrow goes.
    function navInfo(): string { return root.navInfo() }
    function goHome(): string { root.goHome(); return root.navInfo() }
    function goBack(): string { root.backOrClose(); return root.navInfo() }
    // The Keys overlay, for checks: toggle it, move through its groups, fold
    // one as a click would, or press a group's Open. Each answers keysInfo.
    function keys(): string { root.toggleKeys(); return root.keysInfo() }
    function keysInfo(): string { return root.keysInfo() }
    function keysMove(step: int): string { root.keysMove(step); return root.keysInfo() }
    function keysClick(i: int): string { root.keysClicked(i); return root.keysInfo() }
    function keysOpenGroup(i: int): string { root.keysOpenGroup(i); return root.keysInfo() }
    // For checking the transitions: open a page as a click would (a push).
    function page(name: string): string {
      if (name === "settings") root.openSettings()
      else if (name === "connection") root.openConnection()
      else if (name === "ready") root.openReady()
      else if (name === "addDevice") root.openAddDevice()
      else if (name === "messages") root.openMessagesView(-1)
      else if (name === "contacts") root.openContactsView()
      else if (name === "apps") root.openAppsView()
      else { root.settingsOpen = false; root.messagesOpen = false; root.contactsOpen = false; root.appsOpen = false }
      return root.targetPage
    }
    function slowMotion(factor: real): string { root.motion = factor > 0 ? factor : 1; if (messagesView) messagesView.motion = root.motion; if (contactsView) contactsView.motion = root.motion; if (root.phone) root.phone.turnMotion = root.motion; return String(root.motion) }
    function unreadOnly(): string { root.toggleUnreadOnly(); return JSON.stringify({ on: root.unreadOnly, shown: root.sms ? root.sms.shownThreads.count : 0 }) }
    function forgetLastThread(): string { root.persistSettings({ lastThread: {} }); return "ok" }
    // Demo: the demo device's features in a state, to look at what a section
    // says ("ask", "stopped", "broke", "unmounted": its storage did not
    // mount; "" as set up). Kept until `live`.
    function demoFeature(kind: string): string {
      if (!root.phone || !root.phone.demo || !root.device) return "demo only"
      root.phone.demoFeature = kind
      // "broke": contacts worked and stopped, and allowing them again did not work.
      var did = String(root.device.id)
      var label = "Allow contacts for KDE Connect on " + Model.deviceLabel(root.device)
      root.phone.setPending(did, "names", kind === "broke" ? { text: "Did not work: " + label, wait: false, failed: true, at: Date.now(), tried: "it did not work at: " + label } : null)
      root.phone.readFeatures(did, true)
      return JSON.stringify({ notifications: root.sectionNotes.notifications, contacts: root.sectionNotes.contacts ? root.sectionNotes.contacts.kind : "", card: root.problemCard ? root.problemCard.problem.key : "", marks: root.marks })
    }
    // Demo: this computer's Bluetooth and the viewed device's match in a
    // state (ready, off, adapter, missing, audio, unpaired, unkept, dropped),
    // for Calls here's row, the problems it counts, what its Fix would run
    // and the missed-call card. "waiting" (the phone not paired, the plugin
    // waiting for it) and "failed" (a step did not work) also set the row's
    // pending state; nothing real runs, and a demo's Fix shows no password
    // card: the answer's plan is what the Fix would run. Kept until `live`.
    function demoBluetooth(kind: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      if (Model.DEMO_BLUETOOTH_STATES.indexOf(kind) < 0) return "no state " + kind
      var base = kind === "waiting" ? "unpaired" : kind === "failed" ? "unkept" : kind
      root.phone.showDemoBluetooth(base)
      if (root.device) {
        var id = String(root.device.id)
        var pend = kind === "waiting" ? { text: "Pair " + Model.deviceLabel(root.device) + " with this computer over Bluetooth", wait: true, waitFor: "bt:pair", failed: false, at: Date.now(), tried: "" }
          : kind === "failed" ? { text: "That did not work", wait: false, failed: true, at: Date.now(), tried: "it could not keep the phone for calls" }
          : null
        root.phone.setPending(id, "callsHere", pend)
      }
      var row = root.device ? root.featureRowsFor(root.device).filter(function(r) { return r.key === "callsHere" })[0] : null
      var mine = root.allProblems.filter(function(p) { return !!row && p.affects.indexOf(row.key) >= 0 })
      return JSON.stringify({ state: row ? row.state : "", detail: row ? row.detail : "", steps: row ? row.steps.map(function(s) { return s.label }) : [], pending: row ? row.pending : null,
                              plan: row ? Model.featurePlan(row).map(function(s) { return s.fix.verb + " " + s.fix.what + (s.fix.arg ? " " + s.fix.arg : "") }) : [],
                              problems: mine.map(function(p) { return p.key }), problemCount: root.settingsIssues, offer: root.callOffer })
    }
    // Demo: sample failing checks on this computer, to look at the fixes and
    // the gear's dot (kept until `live`; a demo starts if none runs).
    function demoSetup(): string {
      if (!root.phone) return "no service"
      if (!root.phone.demo) root.enterDemo("")
      root.phone.demoChecks = true
      root.phone.setupChecks = [
        { key: "installed", ok: true, label: "KDE Connect installed", status: "Installed", detail: "", fix: "", fixLabel: "" },
        { key: "running", ok: true, label: "KDE Connect running", status: "Running", detail: "", fix: "", fixLabel: "" },
        { key: "firewall", ok: false, label: "Firewall lets devices in", status: "Closed", detail: "Ports 1714:1764 are closed; allow them from 192.168.1.0/24", fix: "firewall", fixLabel: "Allow" },
        { key: "network", ok: true, label: "On a network", status: "192.168.1.0/24", detail: "", fix: "", fixLabel: "" },
        { key: "screen", ok: false, label: "scrcpy and adb", status: "Missing", detail: "Needed to open a device's screen and apps", fix: "screen", fixLabel: "Install" }
      ]
      return JSON.stringify({ issues: root.computerIssues })
    }
    // Screen and apps on the viewed device: its page, as the device's row
    // would open it; what the page shows. demoScreen: a made-up state
    // (tools, pair, off, unauthorized, away, ready, the default; demo only).
    function screen(): string { if (root.device) root.openScreenSetup(String(root.device.id)); return root.screenInfo() }
    function screenInfo(): string { return root.screenInfo() }
    // From anywhere on the viewed device (#119): its page, as its row would
    // open it; what the page shows. demoReach: a made-up network (ready,
    // setup, pick, none, isolated, lost; demo only). reachAddress: an address as
    // typed and Entered on the page (demo only: nothing reaches KDE Connect).
    function reach(): string { if (root.device) root.openReach(String(root.device.id)); return root.reachInfo() }
    function reachInfo(): string { return root.reachInfo() }
    function demoReach(kind: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.phone.demoNetworkKind = kind === "ready" ? "" : kind
      root.phone.demoChecks = true
      var checks = root.phone.setupChecks.filter(function(c) { return c.key !== "mesh" })
      root.phone.setupChecks = checks.concat([Model.demoMeshCheck(kind)])
      if (root.device) root.phone.readFeatures(String(root.device.id), true)
      return root.reachInfo()
    }
    function reachAddress(text: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.reachAddressSet(text)
      return root.reachInfo()
    }
    function demoScreen(kind: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.phone.demoScreenKind = kind || "ready"
      if (root.device) root.phone.readScreen(String(root.device.id))
      return root.screenInfo()
    }
    // Where a docked screen goes on this panel's screen: the chip's place
    // (what the bridge's watcher gets), for checks.
    // Where the viewed device's docked screen would open, from the shape the
    // panel knows now (the status, else the one kept), for checks.
    function dockRect(): string { return JSON.stringify(root.device ? root.dockRectFor(String(root.device.id)) : null) }
    function dockCtx(): string { return JSON.stringify(Object.assign({ monitor: panel.screen ? panel.screen.name : "" }, root.dockCtx())) }
    // Demo only: a watcher's event as it would come (refit, revealed), for
    // a check driven from outside with a stand-in window.
    function screenEvent(json: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      var ev = JSON.parse(json)
      if (ev.ev === "refit") root.phone.screenTurn = Object.assign({ at: Date.now() }, ev)
      else if (ev.ev === "revealed") root.phone.screenRevealed(String(ev.device || ""))
      else if (ev.ev === "picture") root.phone.screenPicture(String(ev.device || ""), String(ev.still || ""))
      return "ok"
    }
    // Demo only: the docked screen turning or folding, as the watcher
    // reports it (kind: turn or morph), on this panel's screen.
    function demoTurn(kind: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      var from = root.dockRectFor("demo")
      var shape = kind === "turn" ? [2400, 1080] : [2176, 1812]
      var to = Model.dockRect(Object.assign({ display: shape }, root.dockCtx()))
      root.phone.screenTurn = { kind: kind === "turn" ? "turn" : "morph", angle: -90, from: [from.x, from.y, from.w, from.h],
        to: [to.x, to.y, to.w, to.h], monitor: panel.screen ? panel.screen.name : "", device: "demo", at: Date.now() }
      demoReveal.restart()
      return JSON.stringify(root.phone.screenTurn)
    }
    // Demo only: the Screen shortcut as a click would (docked, the card
    // becomes the window; a demo opens none, so it grows back).
    function pressScreen(): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.runAction("screen")
      return JSON.stringify({ opening: root.screenOpening, rect: root.screenOpeningRect })
    }
    function pressScreenAction(key: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.screenAction(key)
      return root.screenInfo()
    }
    // Demo: the phone away, last seen 12 minutes ago on this network.
    function demoAway(): string {
      if (!root.phone) return "no service"
      root.enterDemo("away")
      root.phone.searchedAt = 0
      return "ok"
    }
    // Demo only: one device of the demo away, and viewed (demo many: its
    // second device, by id, nickname or name). The rest stay as they are.
    // It lands on the device's main page, where the away card is, as a chip
    // does: Messages left open would refuse a device with no texts (#756).
    function demoAwayOn(key: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      var d = root.phone.findDevice(key)
      if (!d) return "no device " + key
      if (!root.phone.showDemoAway(d.id)) return "no device " + key
      root.phone.searchedAt = 0
      if (root.opened) root.switchDevice(d.id, true); else root.phone.view(d.id)
      return "ok"
    }
    // Demo only: Why? on the away card, as a click would (toggles); what the
    // card shows.
    function pressAwayWhy(): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      if (!root.device || root.device.reachable !== false) return "the viewed device is not away"
      root.awayWhy = !root.awayWhy
      return JSON.stringify({ why: root.awayWhy, lines: root.awayInfo.lines.concat(root.awayWhy ? root.awayInfo.why : []) })
    }
    // Reconnect on the viewed device, as its button would; what it shows.
    function reconnect(): string {
      if (root.phone) root.phone.searchDevices(false)
      return JSON.stringify(root.awayInfo)
    }
    // A check ignored (or not), as its Ignore / Undo would.
    function ignoreCheck(key: string, on: bool): string { root.ignoreCheck(key, on); return JSON.stringify({ ignored: root.ignoredChecks, issues: root.computerIssues }) }
    // Demo only: press a notification's action as a click would, to check
    // what follows in the panel. Refused on live data, where it would act on
    // the phone.
    function pressAction(index: int, action: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      var n = root.notifications[index]
      if (!n) return "no notification " + index
      root.phone.notificationAction(n, action)
      root.markNotificationSeen(n)
      return JSON.stringify({ unread: root.sms ? root.sms.unreadCount : -1 })
    }
    // Demo only: the code each notification shows ("" for none), and its
    // Copy button pressed. Refused on live data: a code is private.
    function noteCodes(): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      return JSON.stringify(root.notifications.map(function(n) { return root.noteCode(n) }))
    }
    function pressCopyCode(index: int): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      var n = root.notifications[index]
      if (!n) return "no notification " + index
      if (root.noteCode(n) === "") return "no code"
      root.copyCode(n)
      return "ok"
    }
    // Demo only: dismiss a notification as a click on its X would, to look
    // at the waiting ring. Refused on live data.
    function pressDismiss(index: int): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      var n = root.notifications[index]
      if (!n) return "no notification " + index
      root.phone.dismiss(n)
      return "ok"
    }
    // Demo only: the Notifications header's dismiss all, as a click would.
    // Refused on live data.
    function pressDismissAll(): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      if (root.dismissableNotes.length === 0) return "nothing to dismiss"
      root.phone.dismissAll()
      return "ok"
    }
    function expandNotification(index: int): string { root.toggleExpanded(root.notifications[index]); return JSON.stringify(root.expandedNotes) }
    // Groups (#435): what the section draws, a group opened or folded as its
    // header's click, and its dismiss all as a click (demo only).
    function groupsInfo(): string {
      return JSON.stringify({
        groups: root.notifGroups.map(function(g) { return { key: g.key, app: g.app, count: g.count, dismissable: g.dismissable, open: root.openGroups[g.key] === true, ids: g.notes.map(function(n) { return n.id }) } }),
        rows: root.notifRows.map(function(r) { return r.kind === "header" ? "header:" + r.group : r.note.id + (r.member ? ":member" : "") }),
        cursor: root.notifIndex })
    }
    function toggleGroup(index: int): string {
      var g = root.notifGroups[index]
      if (!g || g.count < 2) return "no group at " + index
      root.toggleGroup(g.key)
      return root.openGroups[g.key] === true ? "open" : "folded"
    }
    function pressDismissGroup(index: int): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      var g = root.notifGroups[index]
      if (!g || g.dismissable === 0) return "nothing to dismiss at " + index
      root.phone.dismissGroup(g)
      return "ok"
    }
    function toast(text: string): string { if (root.phone) root.phone.report(text, false); return "ok" }
    // Many devices. A device is its id, nickname or name. Every verb acts on
    // the viewed device; `view` picks it, `openOn` opens the panel on it.
    function view(key: string): string {
      var d = root.phone ? root.phone.findDevice(key) : null
      if (!d) return "no device " + key
      // Closed: the next open lands on it (Service.viewOnOpen).
      if (root.opened) root.switchDevice(d.id); else root.phone.requestView(d.id)
      return "ok"
    }
    function openOn(key: string): string {
      var d = root.phone ? root.phone.findDevice(key) : null
      if (!d) return "no device " + key
      root.phone.requestView(d.id)
      if (root.opened) root.switchDevice(d.id); else root.openFromHotkey()
      return "ok"
    }
    // Settings for devices: open a scope ("root", "defaults", or a device's
    // id, nickname or name) as a click would, and what its page lists.
    function settingsScope(key: string): string {
      if (!root.settingsOpen) { root.openFromHotkey(); root.openSettings() }
      if (key === "root" || key === "defaults") root.openScope(key)
      else {
        var d = root.phone ? root.phone.findDevice(key) : null
        if (!d) return "no device " + key
        root.openScope(String(d.id))
      }
      root.snapPage()
      return root.settingsInfo()
    }
    function settingsRowsInfo(): string { return root.settingsInfo() }
    // What needs the user (the status, the gear's dot, the main page's card
    // and the dots on what it affects), whether the card shows now, and the
    // ask a click on an affected action brings (askFix, pressShortcut).
    function closeBanner(): string { root.closeProblemCard(); return "closed" }
    function askInfo(): string { return root.fixAskInfo() }
    function askNotNow(): string { root.closeFixAsk(); return root.fixAskInfo() }
    function askFix(): string { root.fixAskFix(); return root.fixAskInfo() }
    function pressShortcut(key: string): string { root.runAction(key); return root.fixAskInfo() }
    function problems(): string {
      return JSON.stringify({ count: root.settingsIssues, card: problemCardBody.open, shown: root.problemCard ? root.problemCard.problem.key : "", more: root.problemCard ? root.problemCard.more : 0,
                              marks: root.marks, closed: root.closedProblems.length, line: Model.problemsLine(root.allProblems),
                              problems: root.allProblems.map(function(p) { return { where: p.where === "computer" ? "computer" : "device", key: p.key, label: p.label } }) })
    }
    // Demo only: a made-up caller ringing, or a call missed, on the viewed
    // device; through Bluetooth (#59) also active, dialing, waiting, held,
    // ended; "none" ends it.
    function demoCall(kind: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.phone.showDemoCall(kind)
      return JSON.stringify(root.call)
    }
    // Demo only: press one of the call card's buttons as a click would
    // (answer, answerPhone, decline, hangup, mute, audioHere, keypad,
    // holdAnswer, endAnswer, declineOther, swap, merge, callBack). Never
    // live: each reaches a real call.
    function pressCall(key: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.callPress(key)
      return JSON.stringify({ call: root.call, buttons: root.callButtons.map(function(b) { return b.key }), keypad: root.callKeypad, offer: root.callOffer })
    }
    // Demo only: the missed-call offer's No thanks (none) or Open Calls here (open).
    function pressCallOffer(key: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      if (key !== "none" && key !== "open") return "none or open"
      root.callOfferPress(key)
      return JSON.stringify({ offer: root.callOffer })
    }
    function closeCall(): string { if (root.phone) root.phone.closeCall(); return JSON.stringify(root.call) }
    // Demo only: Text back, without focusing the composer (scripted).
    function pressTextBack(): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.textBack(root.call, false)
      return JSON.stringify({ device: root.device ? root.device.id : "", call: root.call })
    }
    // Demo only: Text back to any number, as from a call.
    function demoTextTo(number: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.textBack({ device: root.device ? String(root.device.id) : "", number: number, who: "" }, false)
      return "ok"
    }
    // Demo only: a contact's Message, without focusing the composer (scripted).
    function demoMessageContact(number: string): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.messageContact(number, "", false)
      return "ok"
    }
    // Between Messages and Contacts, as the buttons (c, m) and a recent text
    // would; none of them focuses a text field (scripted).
    function pressThreadContact(): string { return root.messagesOpen && messagesView && messagesView.openThreadContact() ? "ok" : "no contact" }
    function pressContactThread(): string { return root.contactsOpen && contactsView && contactsView.messageOpenCard(false) ? "ok" : "no conversation" }
    function pressRecent(i: int): string {
      if (!root.contactsOpen || !contactsView || i < 0 || i >= contactsView.recent.length) return "no text " + i
      contactsView.openRecent(i)
      return "ok"
    }
    // Esc on the panel (not in a text field), as the key would.
    // Where the panel's card is on the desktop (for screenshots that show
    // the panel and nothing else): x, y, width, height in global pixels.
    function cardRect(): string {
      var o = panel.cardOrigin
      var sx = panel.screen ? panel.screen.x : 0, sy = panel.screen ? panel.screen.y : 0
      return JSON.stringify({ x: Math.round(sx + o.x), y: Math.round(sy + o.y), w: Math.round(panel.contentWidth), h: Math.round(panel.contentHeight) })
    }
    // Where dev/clip-check points (messages open): the newest message's text
    // shown whole and the conversations' search, x, y, width, height in
    // global pixels, each null when not shown.
    function clipTargets(): string {
      var t = root.messagesOpen && messagesView ? messagesView.clipTargets() : { bubble: null, field: null }
      var sx = panel.screen ? panel.screen.x : 0, sy = panel.screen ? panel.screen.y : 0
      for (var k in t) if (t[k]) { t[k].x += sx; t[k].y += sy }
      return JSON.stringify(t)
    }
    // The arrows, as pressed (dx, dy each -1, 0 or 1): never Enter, so a
    // check cannot open anything into a text field.
    function move(dx: int, dy: int): string { keyCatcher.moveRequested(dx, dy); return JSON.stringify({ section: root.focusSection, settingsIndex: root.settingsIndex }) }
    function pressEscape(): string { keyCatcher.closeRequested(); return JSON.stringify({ messages: root.messagesOpen, contacts: root.contactsOpen, apps: root.appsOpen, open: root.opened }) }
    // Never a key that focuses a text field on the page shown (the
    // composer, To, a search, a reply): as pressEnter, it would put
    // keystrokes meant for another window into it.
    function pressKey(t: string): string {
      var focusesField = root.contactsOpen ? t === "/"
        : root.messagesOpen ? t === "i" || t === "n" || t === "/"
        : root.appsOpen ? t === "/"
        : !root.settingsOpen && t === "r" && root.cursorActive && root.focusSection === "notifications"
      if (focusesField) return "refused: the key would focus a text field here"
      keyCatcher.textKey(t, 0)
      return root.appsInfo()
    }
    // Never where Enter would focus a text field (a reply, the composer, a
    // setting): keystrokes meant for another window would land in it.
    function pressEnter(): string {
      var focusesField = root.messagesOpen || root.contactsOpen || root.settingsOpen
        || (root.mainView && root.focusSection === "notifications")
      if (focusesField) return "refused: Enter would focus a text field here"
      keyCatcher.activateRequested()
      return root.appsInfo()
    }
    function appsInfo(): string { return root.appsInfo() }
    // A feature's switch on the device page shown (as a click on it), and
    // what the main page then has of the screen.
    function switchFeature(key: string, on: bool): string {
      var i = root.settingsRows.findIndex(function(r) { return r.kind === "feature" && r.key === key })
      if (i < 0) return "no such row here"
      root.featureSwitch(root.settingsRows[i], on)
      return "ok"
    }
    function screenFeatureInfo(): string {
      return JSON.stringify({ on: !!root.device && root.screenOnFor(root.device.id), apps: root.allApps.length,
                              screenShortcut: root.actions.some(function(a) { return a.key === "screen" }) })
    }
    function pressHeaderButton(): string { root.headerButton(); return root.targetPage }
    // For checks: the card a password fix shows first (nothing runs until
    // Continue); cancelRoot puts it away.
    function askRoot(what: string): string { if (root.phone) root.phone.askRoot(what, null); return "asked" }
    function cancelRoot(): string { if (root.phone) root.phone.cancelRoot(); return "cancelled" }
    function rootAsk(): string { return JSON.stringify(root.phone ? root.phone.rootAsk : null) }
    function pinApp(pkg: string, on: bool): string { root.pinApp({ package: pkg }, on); return root.appsInfo() }
    // A window's sound (#129), as its tile's badge and the card's clicks
    // would: the card for an app (its package) or the screen (""); a place
    // chosen (it opens again); the card's volume here; what it shows.
    // demoWindow marks a demo app's window open (its badge), never a real one.
    function soundCard(pkg: string): string {
      var app = pkg === "" ? null : root.allApps.filter(function(a) { return a.package === pkg })[0]
      if (pkg !== "" && !app) return "no such app"
      root.openSoundCard(app)
      return root.soundInfo()
    }
    function chooseSound(key: string): string { root.chooseSound(key); return root.soundInfo() }
    function soundVolume(level: real): string { root.soundVolume(level); return "ok" }
    function soundMute(): string { root.soundMute(); return "ok" }
    function soundInfo(): string { return root.soundInfo() }
    function demoWindow(name: string, open: bool): string {
      if (!root.phone || !root.phone.demo) return "demo only"
      root.phone.setDemoWindow(name, open)
      return JSON.stringify(root.allApps.filter(function(a) { return a.open }).map(function(a) { return a.name + ":" + a.sound }))
    }
    function pressDelete(): string { keyCatcher.deleteRequested(); return root.appsInfo() }
    // The right-click menu, opened as a right-click at x, y would.
    function pageMenu(x: int, y: int): string { root.openPageMenu(x, y); return JSON.stringify({ open: root.pageMenuOpen }) }
    // Checks while editing, as a click or a drag would: a section's switch, a
    // shortcut or bar indicator added or taken away, a section or a chosen
    // tile moved (glide), a bar switch.
    function editSection(key: string): string { root.toggleSectionShown(key); return JSON.stringify({ media: root.profile.showMedia, actions: root.profile.showShortcuts, notifications: root.profile.showNotifications, photos: root.profile.showPhotos, received: root.profile.showReceived }) }
    function editShortcut(key: string): string { root.toggleShortcutOnPage(key); return JSON.stringify(root.shortcutOrder) }
    function editMoveSection(key: string, delta: int): string { sectionMove.step(root.drawnSections.indexOf(key), delta); return "ok" }
    function editMoveShortcut(key: string, delta: int): string { tileMove.step(root.shownShortcutOrder.indexOf(key), delta); return "ok" }
    // A right-click on a device's chip (id, nickname or name; "" the first).
    function rightClickChip(key: string): string {
      var d = key === "" ? null : (root.phone ? root.phone.findDevice(key) : null)
      root.editFromBar(d ? String(d.id) : "")
      return JSON.stringify({ editing: root.editing, device: root.device ? String(root.device.id) : "" })
    }
    function editBar(key: string): string { root.toggleBarOnPage(key); return JSON.stringify(root.barOrder) }
    function editBarFlag(key: string): string { root.toggleBarFlagOnPage(key); return JSON.stringify({ batteryLowOnly: root.profile.batteryLowOnly, showCalls: root.profile.showCalls }) }
    function editMoveBar(key: string, delta: int): string { barMove.step(root.barOrder.indexOf(key), delta); return "ok" }
    // Edit the page in place, and again to finish; what editing shows.
    function edit(): string {
      root.toggleEditing()
      return JSON.stringify({ editing: root.editing, sections: root.drawnSections, shortcuts: root.shortcutOrder, bar: root.barOrder })
    }
    // Checks: a settings row pressed as a click would; a nickname entered as
    // Enter in its field would; an icon picked (hex, "" for its kind).
    function pressSetting(index: int): string { root.activateSetting(index); return root.settingsInfo() }
    function nickname(text: string): string { settingsView.nicknameSet(text); return root.settingsInfo() }
    function pickIcon(code: string): string { settingsView.iconSet(code); return root.settingsInfo() }
    // A settings row moved one step as the keyboard would (Reorder's glide);
    // the order's state right after, for checks.
    function glide(kind: string, pos: int, delta: int): string {
      var ok = settingsView.glideMove(kind, pos, delta)
      var o = settingsView.orderFor(kind)
      return JSON.stringify({ ok: ok, from: o ? o.from : null, to: o ? o.to : null, count: o ? o.count : null, sizes: o ? o.sizes : null, extent: o ? o.movingExtent : null })
    }
    // A tab dropped at another tab's place, as a drag would (checks the
    // order kept for devices without a tab).
    function dragTab(from: int, to: int): string {
      root.dropTab(from, to)
      return JSON.stringify(root.pairedDevices.map(function(x) { return x.id }))
    }
    function moveDevice(key: string, delta: int): string {
      var d = root.phone ? root.phone.findDevice(key) : null
      if (!d) return "no device " + key
      root.moveDevice(String(d.id), delta)
      return JSON.stringify(root.pairedDevices.map(function(x) { return x.id }))
    }
    function tabs(): string {
      var list = root.phone ? root.phone.ordered : []
      return JSON.stringify({ shown: root.manyDevices, viewed: root.device ? root.device.id : "",
        tabs: root.tabDevices.map(function(d) { return d.id }),
        pill: root.phone ? root.phone.pill.chips.map(function(c) { return { id: c.id, text: c.text, bubble: c.bubble, dimmed: c.dimmed } }) : [],
        resting: root.phone ? root.phone.pill.resting : null, pairing: root.phone ? root.phone.pill.pairing : false })
    }
    function devices(): string { return JSON.stringify(Model.devicesListRows(root.snapshot, root.profilesRead, root.lowPercent).map(function(r) { return r.kind + ":" + r.title + ":" + r.status.split(" ·")[0] })) }
    function fold(key: string): string { root.toggleCollapsed(key); return JSON.stringify(root.collapsed) }
    function pageState(): string {
      return JSON.stringify({ target: root.targetPage, shown: root.shownPage, running: pageSwap.running,
                              opacity: Math.round(pageHost.opacity * 100) / 100, slide: Math.round(pageHost.slide) })
    }
    function smsStatus(): string {
      var s = root.sms
      if (!s) return "{}"
      return JSON.stringify({ active: s.active, ready: s.ready, threads: s.threads.count, unread: s.unreadCount,
        open: s.openThreadId, loaded: s.messages.count, hasMore: s.hasMore, loading: s.loading,
        contacts: s.peopleCount, error: s.lastError, composerFocused: messagesView ? messagesView.composerFocused : false,
        newMessage: messagesView && messagesView.newMode ? { to: messagesView.recipients.map(function(r) { return r.number }), typed: messagesView.toText, suggestions: messagesView.suggestions.length } : null,
        search: messagesView ? messagesView.searchText : "",
        threadCursor: messagesView ? messagesView.threadCursor : -1, messageCursor: messagesView ? messagesView.messageCursor : -1,
        contact: messagesView && messagesView.openCard ? String(messagesView.openCard.id) : "" })
    }
    function loadOlder(): string { if (root.sms) root.sms.loadMore(); return "ok" }
    // The jump buttons (JumpButton): page, threads, conversation, contacts.
    // jumpInfo says which show and how far each list is from its end;
    // jumpAway scrolls one `screens` screens from it, as the wheel would;
    // pressJump clicks one.
    function jumpInfo(): string {
      var all = root.jumpButtons(), out = {}
      for (var k in all) {
        var j = all[k]
        out[k] = j ? { showing: j.showing, distance: Math.round(j.distance), height: j.flickable ? Math.round(j.flickable.height) : 0, label: j.label } : null
      }
      return JSON.stringify(out)
    }
    function jumpAway(which: string, screens: real): string {
      var j = root.jumpButtons()[which]
      if (!j || !j.flickable) return "none"
      var f = j.flickable
      var top = f.originY, bottom = f.originY + Math.max(0, f.contentHeight - f.height)
      var y = j.edge === "bottom" ? bottom - screens * f.height : top + screens * f.height
      f.contentY = Math.max(top, Math.min(bottom, y))
      return jumpInfo()
    }
    function pressJump(which: string): string {
      var j = root.jumpButtons()[which]
      if (!j || !j.showing) return "hidden"
      j.go()
      return "ok"
    }
    function searchThreads(q: string): string {
      if (!root.sms) return "0"
      if (messagesView) messagesView.setSearch(q); else root.sms.setQuery(q)
      return String(root.sms.shownThreads.count)
    }
    // Scripted: shows the new-message pane without focusing anything.
    function newMessage(query: string): string {
      root.openFromHotkey(); root.openMessagesView(-1)
      messagesView.startNew(false)
      messagesView.setToText(query)
      return JSON.stringify(messagesView.suggestions.map(function(c) { return { hasName: c.name !== "", tid: c.tid } }))
    }
    function firstThreads(n: int): string {
      var s = root.sms, out = []
      for (var i = 0; s && i < Math.min(n, s.threads.count); i++) { var t = s.threads.get(i); out.push({ tid: t.tid, unread: t.unread, group: t.group }) }
      return JSON.stringify(out)
    }
    function media(action: string): string { if (root.phone) root.phone.mediaAction(action); return "ok" }
    function volume(percent: int): string { root.setVolumeWish(percent / 100); return "ok" }
    function showPlayer(index: int): string { root.showPlayer(index); return String(root.shownPlayer) }
    function seekTo(index: int, seconds: int): string {
      var p = root.players[index]
      if (!p || !root.phone) return "no player at " + index
      root.phone.seek(p, seconds)
      return "ok"
    }
    function demo(kind: string): string { root.enterDemo(kind); return "demo " + kind }
    function openReply(index: int): string {
      var n = root.notifications[index]
      if (!n || !n.replyId) return "no replyable notification at " + index
      root.cursorActive = true; root.focusSection = "notifications"; root.notifIndex = Math.max(0, root.rowOfNote(n.id))
      root.openReply(n)
      return "ok"
    }
    // Files: what the section holds; a received file forgotten, as its ×.
    function filesInfo(): string {
      return JSON.stringify({ photos: root.photos.map(function(p) { return p.name }), received: root.received.map(function(r) { return r.name }),
        albums: root.photoInfo && root.photoInfo.albums ? root.photoInfo.albums.map(function(a) { return a.name }) : [],
        state: root.photoInfo ? { ok: root.photoInfo.ok, missing: root.photoInfo.missing || "" } : null })
    }
    function dismissReceived(index: int): string {
      if (root.phone) root.phone.dismissReceived(root.received[index])
      return JSON.stringify(root.received.map(function(r) { return r.name }))
    }
    function live(): string { if (root.phone) root.phone.showLive(); root.leaveDemo(); return "live" }
    // The phone Add a device's QR code is for, as its toggle would: android or ios.
    function appPlatform(platform: string): string { root.setAppPlatform(platform); return root.appPlatform }
    // Preview with a demo phone (on) or Back to setup (off), as the buttons would.
    function preview(on: bool): string {
      if (on) root.startPreview(); else root.backToSetup()
      return JSON.stringify({ preview: !!root.phone && root.phone.preview, demo: !!root.phone && root.phone.demo })
    }
    function settings(): string { root.openFromHotkey(); root.openSettings(); return "ok" }
    function toggleLayout(key: string): string { root.toggleLayout(key); return "ok" }
    // Scripted: shows the send-text composer with `text` in it, never focused.
    function compose(text: string): string {
      root.composing = text !== "-"
      composerField.text = text === "-" ? "" : text
      return JSON.stringify({ open: root.composing, focused: root.composerFocused, hint: Model.composerHint(composerField.text, root.device, root.can.ping === true) })
    }
    function toggleShortcut(key: string): string { root.toggleShortcutKey(key); return "ok" }
    function moveShortcut(key: string, delta: int): string { root.moveShortcutKey(key, delta); return "ok" }
    function moveSection(key: string, delta: int): string { root.moveSectionKey(key, delta); return JSON.stringify(root.sectionOrder) }
    function toggleBar(key: string): string {
      if (key === "batteryLowOnly" || key === "showCalls") { var flag = {}; flag[key] = !root.editProfile[key]; root.persistScoped(flag) }
      else root.persistScoped({ barIndicators: Model.toggleBarIndicator(root.editProfile.barIndicators, key) })
      return JSON.stringify({ indicators: root.editProfile.barIndicators, lowOnly: root.editProfile.batteryLowOnly, calls: root.editProfile.showCalls })
    }
    function moveBar(key: string, delta: int): string { root.moveBarIndicator(key, delta); return JSON.stringify(root.barIndicators) }
    function resetShortcuts(): string { root.resetShortcuts(); return "ok" }
    // Who holds the keyboard: the key catcher, not a text field.
    function focusInfo(): string { return JSON.stringify({ keyCatcher: keyCatcher.activeFocus, blocked: keyCatcher.blocked }) }
    // What the panel is showing, so a check can assert on the picture.
    function status(): string {
      return JSON.stringify({
        opened: root.opened,
        messagesOpen: root.messagesOpen,
        contactsOpen: root.contactsOpen,
        appsOpen: root.appsOpen,
        preview: !!root.phone && root.phone.preview,
        editing: root.editing,
        call: root.call,
        daemon: root.phone ? root.phone.daemon : false,
        device: root.device ? root.device.name : null,
        reachable: root.reachable,
        here: root.deviceHere,
        hereOnly: root.device ? root.hereOnlyLines[String(root.device.id)] || "" : "",
        bar: Model.barText(root.device, root.barIndicators, { lowPercent: root.lowPercent, lowOnly: root.batteryLowOnly,
          notifications: root.notifications.length, messages: root.sms ? root.sms.unreadCount : 0,
          playing: !!root.phone && root.phone.nowPlaying !== "" }),
        bubble: Model.barBubble(root.device, root.barIndicators, root.notifications.length),
        meta: Model.metaLine(root.snapshot, root.device),
        battery: Model.batteryText(root.device),
        players: root.players.map(function(p) {
          return { app: Model.playerApp(p.identity, root.device ? root.device.name : ""),
                   title: p.trackTitle, playing: p.isPlaying,
                   position: Math.round(p.position), length: Math.round(p.length),
                   canSeek: p.canSeek, positionSupported: p.positionSupported,
                   volume: p.volumeSupported ? p.volume : null }
        }),
        notifications: root.notifications.length,
        actionStatus: root.phone ? root.phone.actionStatus : "",
        busy: root.phone ? Object.keys(root.phone.busy) : [],
        watchError: root.phone ? root.phone.watchError : "",
        settingsOpen: root.settingsOpen,
        layout: { showShortcuts: root.showShortcuts, showMedia: root.showMedia, showNotifications: root.showNotifications, showPhotos: root.showPhotos, showReceived: root.showReceived },
        files: { photos: root.photos.length, received: root.received.length, state: root.photoInfo ? { ok: root.photoInfo.ok, loading: !!root.photoInfo.loading, missing: root.photoInfo.missing || "", error: root.photoInfo.error || "" } : null },
        shortcuts: root.shortcutOrder,
        sections: root.sections,
        shownPlayer: root.shownPlayer,
        volume: { reported: root.reportedVolume, wish: root.volumeWish, shown: root.shownVolume },
        shownPlaying: cardRepeater.itemAt(root.shownPlayer) ? cardRepeater.itemAt(root.shownPlayer).playing : null,
        cardsBuilt: root.cardsBuilt,
        sectionOrder: root.sectionOrder, settingsIndex: root.settingsIndex,
        composing: root.composing, composerFocused: root.composerFocused, replying: root.replyingTo, cursor: root.cursorActive ? root.focusSection + ":" + (root.focusSection === "notifications" ? root.notifIndex : root.actionIndex) : "",
        browsed: root.browsedName
      })
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: root.anchorItem
    owner: root.barIdentity
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: root.cardWidth
    contentHeight: root.cardHeight

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      PointerGate { id: pointerGate }
      HoverHandler { onPointChanged: pointerGate.heard(point.scenePosition) }
      // Shift+Enter on an app: it opens as Omarchy's pop-out. A shortcut,
      // so it comes before the catcher, whose Enter carries no modifiers.
      Shortcut {
        sequences: ["Shift+Delete"]
        enabled: root.dismissAllKeyReady && !keyCatcher.blocked
        onActivated: root.phone.dismissAll()
      }
      Shortcut {
        sequences: ["Shift+Return", "Shift+Enter"]
        enabled: root.opened && !keyCatcher.blocked && root.cursorActive
          && (root.appsOpen || (root.mainView && root.focusSection === "apps"))
        onActivated: {
          if (root.appsOpen) appsView.activate(true)
          else root.activateCursor(true)
        }
      }
      blocked: root.replyFocused || root.composerFocused || root.nicknameFocused || root.reachFieldFocused || (root.messagesOpen && !!messagesView && messagesView.composerFocused)
        || (root.contactsOpen && !!contactsView && contactsView.searchFocused)
        || (root.appsOpen && !!appsView && appsView.searchFocused)

      onMoveRequested: function(dx, dy) {
        if (root.fixAsk) return
        // The sound card: ← → among its places, ↑ ↓ its volume here.
        if (root.soundTarget) {
          if (dx !== 0 && root.soundCard) {
            var n = root.soundCard.options.length, i = root.soundCursor
            for (var step = 0; step < n; step++) {
              i = Math.max(0, Math.min(n - 1, i + dx))
              if (root.soundCard.options[i].enabled) break
            }
            if (root.soundCard.options[i].enabled) root.soundCursor = i
          }
          if (dy !== 0 && root.soundCard && root.soundCard.volume)
            root.soundVolume(Math.max(0, Math.min(1, root.soundCard.level - dy * 0.05)))
          return
        }
        if (root.messagesOpen) { messagesView.moveKey(dx, dy); return }
        if (root.contactsOpen) { contactsView.moveKey(dx, dy); return }
        // A key moved it: the cursor slides, and the page follows it.
        if (root.appsOpen) {
          if (root.cursorGlide) root.cursorGlide.keyedAt = Date.now()
          if (!root.cursorActive) { root.cursorActive = true; return }
          appsView.moveKey(dx, dy)
          Qt.callLater(root.followCursor)
          return
        }
        if (root.cursorGlide) root.cursorGlide.keyedAt = Date.now()
        Qt.callLater(root.followCursor)
        if (root.settingsOpen) {
          if (!root.cursorActive) { root.cursorActive = true; return }
          if (dy !== 0) root.settingsIndex = root.nextSettingsRow(root.settingsIndex, dy)
          return
        }
        if (!root.cursorActive) { root.cursorActive = true; root.ensureCursor(); return }
        root.moveCursor(dx, dy)
      }
      onActivateRequested: {
        if (root.phone && root.phone.rootAsk) { root.phone.confirmRoot(); return }
        if (root.soundTarget) { if (root.soundCard) root.chooseSound(root.soundCard.options[root.soundCursor].key); return }
        if (root.fixAsk) { root.fixAskFix(); return }
        if (root.messagesOpen) { messagesView.activateCursor(); return }
        if (root.contactsOpen) { contactsView.activateCursor(); return }
        if (!root.cursorActive) return
        if (root.appsOpen) { appsView.activate(); return }
        if (root.settingsOpen) root.activateSetting(root.settingsIndex, true)
        else root.activateCursor()
      }
      onDeleteRequested: {
        if (root.appsOpen && root.cursorActive) { appsView.forget(); return }
        if (root.mainView && root.cursorActive && root.focusSection === "apps") {
          var app = root.sectionApps[root.appIndex]
          if (app && root.pinnedApps.indexOf(app.package) < 0) root.forgetApp(app)
          return
        }
        if (root.mainView && root.cursorActive && root.focusSection === "received") {
          if (root.phone) root.phone.dismissReceived(root.received[root.receivedIndex])
          return
        }
        if (root.mainView && root.cursorActive && root.focusSection === "notifications") {
          var row = root.notifRows[root.notifIndex]
          if (row && row.kind === "header") { var hg = root.groupOf(row.group); if (hg && hg.dismissable > 0) root.phone.dismissGroup(hg) }
          else if (row && row.note && row.note.dismissable) root.phone.dismiss(row.note)
        }
      }
      onCloseRequested: {
        if (root.phone && root.phone.rootAsk) root.phone.cancelRoot()
        else if (root.soundTarget) root.closeSoundCard()
        else if (root.fixAsk) root.closeFixAsk()
        else if (root.pageMenuOpen) root.closePageMenu()
        else if (root.keysOpen) root.closeKeys()
        else if (root.editing) root.cancelEditing()
        else if (root.messagesOpen) { if (!messagesView.goBack()) root.backOrClose() }
        else if (root.contactsOpen) { if (!contactsView.goBack()) root.backOrClose() }
        else if (root.appsOpen) { if (!appsView.goBack()) root.backOrClose() }
        else if (root.settingsOpen) root.backOrClose()
        else root.close()
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }
      // PgUp/PgDn in messages: the conversation list a screen at a time, as
      // the arrows move it a row; while writing a reply, the open
      // conversation instead. Keys has no page-key handlers and a second
      // Keys.onPressed here would replace the catcher's own, so these are
      // window shortcuts, live only while messages are open.
      Shortcut {
        sequences: ["PgUp"]
        enabled: root.opened && !root.messagesOpen && !root.contactsOpen
        onActivated: root.pageBy(1)
      }
      Shortcut {
        sequences: ["PgDown"]
        enabled: root.opened && !root.messagesOpen && !root.contactsOpen
        onActivated: root.pageBy(-1)
      }
      Shortcut {
        sequences: ["PgUp"]
        enabled: root.opened && root.messagesOpen
        onActivated: if (messagesView) { if (messagesView.typingReply) messagesView.scrollMessages(1); else if (messagesView.inConversation) messagesView.pageMessage(1); else messagesView.pageCursor(1) }
      }
      Shortcut {
        sequences: ["PgDown"]
        enabled: root.opened && root.messagesOpen
        onActivated: if (messagesView) { if (messagesView.typingReply) messagesView.scrollMessages(-1); else if (messagesView.inConversation) messagesView.pageMessage(-1); else messagesView.pageCursor(-1) }
      }
      Shortcut {
        sequences: ["PgUp"]
        enabled: root.opened && root.contactsOpen
        onActivated: if (contactsView) contactsView.pageCursor(1)
      }
      Shortcut {
        sequences: ["PgDown"]
        enabled: root.opened && root.contactsOpen
        onActivated: if (contactsView) contactsView.pageCursor(-1)
      }
      onTextKey: function(t) {
        if (root.soundTarget) { if (t === "m" && root.soundCard && root.soundCard.volume) root.soundMute(); return }
        if (root.fixAsk) return
        // Home: the start, from two pages deep. Esc never means Home.
        if (t === Model.HOME_KEY) { root.goHome(); return }
        if (t === "?") { root.toggleKeys(); return }
        // While Keys shows: Shift+J / Shift+K go through its groups, Shift+O opens one.
        if (root.keysOpen && (t === "J" || t === "K")) { root.keysMove(t === "J" ? 1 : -1); return }
        if (root.keysOpen && t === "O") { root.keysOpenGroup(root.keysCursor); return }
        if (root.contactsOpen) {
          if (!contactsView) return
          if (t === "/") contactsView.focusSearch()
          else if (t === "r") contactsView.refresh()
          else if (t === "g") contactsView.cursorTo(0)
          else if (t === "G") contactsView.cursorTo(1e9)
          // m: the open card's conversation; with no card, Messages.
          else if (t === "m") { if (!contactsView.messageOpenCard(true)) root.openMessagesView(-1) }
          return
        }
        if (root.messagesOpen) {
          if (!messagesView) return
          if (t === "i") messagesView.focusComposer()
          else if (t === "n") messagesView.startNew(true)
          else if (t === "/") messagesView.focusSearch()
          else if (t === "u") root.toggleUnreadOnly()
          // In a conversation: its oldest message loaded, its newest (as
          // its jump button).
          else if (t === "g" && messagesView.inConversation) messagesView.messageTo(1e9)
          else if (t === "G" && messagesView.inConversation) messagesView.messageTo(0)
          else if (t === "g") messagesView.cursorTo(0)
          else if (t === "G") messagesView.cursorTo(1e9)
          else if (t === "c") messagesView.openThreadContact()
          return
        }
        if (root.appsOpen) {
          if (!appsView) return
          if (t === "/") appsView.focusSearch()
          else if (t === "v" && root.cursorActive && (appsView.stops[appsView.cursor] || {}).open) root.openSoundCard(appsView.stops[appsView.cursor])
          else if (t === "p" && root.cursorActive) appsView.togglePin()
          else if ((t === "H" || t === "L") && root.cursorActive) appsView.movePinnedKey(t === "H" ? -1 : 1)
          else if (t === "m") root.openMessagesView(-1)
          return
        }
        if (t === "m") { root.openMessagesView(-1); return }
        if (t === "a" && root.mainView && root.allApps.length > 0) { root.openAppsView(); return }
        if (t === "v" && root.soundKey()) return
        if (t === "o" && root.mainView && root.cursorActive && root.screenOptionsKey()) return
        if (root.settingsOpen) {
          var row = root.settingsRows[root.settingsIndex]
          // Shift+K / Shift+J glide the row like its arrows (Reorder).
          if (root.cursorActive && row && (t === "K" || t === "J")
              && (row.kind === "device" || row.kind === "layout" || ((row.kind === "shortcut" || row.kind === "bar") && row.on)))
            settingsView.glideMove(row.kind, row.pos, t === "K" ? -1 : 1)
          // Screen and apps: its options page.
          else if (root.cursorActive && row && t === "o" && row.kind === "feature" && row.opens === "screen" && row.on !== false) root.openScreenOptionsRow(root.settingsIndex)
          // A device's page: its tabs, as on the main page.
          else if (root.manyDevices && root.tabsOnSettings && t >= "1" && t <= "9") root.tabAt(Number(t) - 1)
          else if (root.manyDevices && root.tabsOnSettings && (t === "H" || t === "L")) root.tabStep(t === "H" ? -1 : 1)
          return
        }
        if (t === "s") { root.openSettings(); return }
        // E: edit this page in place, and again to finish.
        if (t === "E") { root.toggleEditing(); return }
        // Editing: Shift+K / Shift+J move the section under the cursor.
        if (root.editing && (t === "K" || t === "J") && root.cursorActive) {
          sectionMove.step(root.drawnSections.indexOf(root.focusSection), t === "K" ? -1 : 1)
          return
        }
        // On a pinned app: Shift+H / Shift+L move it among the pinned.
        if ((t === "H" || t === "L") && root.mainView && root.cursorActive && root.focusSection === "apps"
            && root.appIndex < root.sectionRows.pinned.length) {
          sectionPins.step(root.appIndex, t === "H" ? -1 : 1)
          root.appIndex = Math.max(0, Math.min(root.sectionRows.pinned.length - 1, root.appIndex + (t === "H" ? -1 : 1)))
          return
        }
        // Tabs (with two or more devices): 1-9, and Shift+H / Shift+L.
        if (root.manyDevices && t >= "1" && t <= "9") { root.tabAt(Number(t) - 1); return }
        if (root.manyDevices && (t === "H" || t === "L")) { root.tabStep(t === "H" ? -1 : 1); return }
        if (t === "c" && root.cursorActive && root.focusSection !== "") {
          root.toggleCollapsed(root.focusSection)
          return
        }
        if (t === "-") { root.nudgeVolume(-0.05); return }
        if (t === "=" || t === "+") { root.nudgeVolume(0.05); return }
        if (t === ",") { root.nudgePosition(-10); return }
        if (t === ".") { root.nudgePosition(10); return }
        if (t === "[" && root.phone) { root.phone.mediaAction("Previous", root.shownPlayerObject); return }
        if (t === "]" && root.phone) { root.phone.mediaAction("Next", root.shownPlayerObject); return }
        if (t === "e" && root.cursorActive && root.focusSection === "notifications") {
          var er = root.notifRows[root.notifIndex]
          if (er && er.kind === "header") root.toggleGroup(er.group)
          else root.toggleExpanded(root.cursorNote)
          return
        }
        if (t === "o" && root.cursorActive && root.focusSection === "notifications") {
          var tn = root.cursorNote
          if (!tn) return
          if (root.isTextNotification(tn)) root.openNotificationConversation(tn)
          else if (root.notificationApp(tn)) root.openApp(root.notificationApp(tn))
          return
        }
        if (t === "y" && root.cursorActive && root.focusSection === "notifications") {
          root.copyCode(root.cursorNote)
          return
        }
        if (t === "r" && root.cursorActive && root.focusSection === "notifications")
          root.openReply(root.cursorNote, true)
      }

      // ---- The page menu (right-click): Edit page, Settings ----
      MouseArea {
        anchors.fill: parent
        z: 20
        visible: root.pageMenuOpen
        acceptedButtons: Qt.LeftButton | Qt.RightButton
        onPressed: root.closePageMenu()
      }
      BorderSurface {
        id: pageMenu
        z: 21
        visible: root.pageMenuOpen
        x: Math.min(root.menuAt.x, parent.width - width - Style.space(6))
        y: Math.min(root.menuAt.y, parent.height - height - Style.space(6))
        width: menuColumn.implicitWidth + Style.space(8)
        height: menuColumn.implicitHeight + Style.space(8)
        radius: Style.cornerRadius
        color: root.bar ? root.bar.background : Color.background
        borderSpec: Border.controlSpec("normal", root.foreground, Color.accent)
        FontMetrics { id: menuGlyphs; font.family: root.fontFamily; font.pixelSize: Style.font.icon }
        Column {
          id: menuColumn
          anchors.centerIn: parent
          // As wide as its widest entry (the entries fill it).
          width: Math.max(menuEdit.implicitWidth, menuScreen.implicitWidth, menuSettings.implicitWidth, menuKeys.implicitWidth)
          MenuEntry {
            id: menuEdit
            glyph: Model.GLYPH.edit
            text: "Edit page"
            onClicked: { root.closePageMenu(); root.startEditing() }
          }
          MenuEntry {
            id: menuScreen
            visible: root.screenOptionsFor(root.device)
            height: visible ? implicitHeight : 0
            glyph: Model.GLYPH.screen
            text: "Screen and apps"
            onClicked: { root.closePageMenu(); root.openScreenOptions() }
          }
          MenuEntry {
            id: menuSettings
            glyph: Model.GLYPH.settings
            text: "Settings"
            onClicked: { root.closePageMenu(); root.openSettings() }
          }
          MenuEntry {
            id: menuKeys
            glyph: Model.GLYPH.keyboard
            text: "Keys"
            onClicked: { root.closePageMenu(); root.toggleKeys() }
          }
        }
      }

      // ---- Keys (#352): every key, over the page the user is on. The page
      //      under it keeps the keyboard, so a key can be tried while the list
      //      stays in reach ----
      // Under it, the page dims as Omarchy's own overlays dim what they
      // cover (the theme's scrim); its keys and clicks still reach the page.
      Rectangle {
        anchors.fill: parent
        z: 9
        visible: keysCard.visible
        radius: Style.cornerRadius
        color: Color.menu.scrim
        opacity: keysCard.opacity
      }
      KeysOverlay {
        id: keysCard
        z: 10
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(8)
        width: parent.width - Style.space(16)
        groups: root.keysGroups
        shown: root.keysOpen
        cursor: root.keysCursor
        unfolded: root.keysUnfolded
        motion: root.motion
        animate: root.keysOpen && opacity > 0.99
        foreground: root.foreground
        // Omarchy's popups surface: its colour and transparency follow the theme.
        panelBackground: Color.popups.background
        fontFamily: root.fontFamily
        onGroupClicked: function(i) { root.keysClicked(i) }
        onOpenRequested: function(i) { root.keysOpenGroup(i) }
      }

      // While it shows, the rest of the panel takes no click (another fix
      // started meanwhile would ask over it).
      Rectangle {
        anchors.fill: parent
        z: 11
        visible: rootCard.visible || soundBox.visible || askBox.visible
        radius: Style.cornerRadius
        color: Qt.alpha(root.bar ? root.bar.background : Color.background, 0.6 * Math.max(rootCard.opacity, soundBox.opacity, askBox.opacity))
        MouseArea {
          anchors.fill: parent
          hoverEnabled: true
          acceptedButtons: Qt.AllButtons
          onWheel: function(wheel) { wheel.accepted = true }
          // The sound card goes with a click beside it; the password card stays.
          onClicked: {
            if (root.phone && root.phone.rootAsk) return
            if (root.soundTarget) root.closeSoundCard()
            else if (root.fixAsk) root.closeFixAsk()
          }
        }
      }
      // ---- A feature that stopped, used: the same card as the page's,
      //      asking to fix it first; Fix carries on with what was asked,
      //      Not now (or Esc) leaves it ----
      BorderSurface {
        id: askBox
        property var shown: null
        readonly property var ask: root.fixAsk
        onAskChanged: if (ask) shown = { problem: ask.problem, more: 0 }
        z: 12
        anchors.centerIn: parent
        width: Math.min(parent.width - Style.space(32), Style.space(420))
        height: askColumn.implicitHeight + Style.space(28)
        radius: Style.cornerRadius
        color: root.bar ? root.bar.background : Color.background
        borderSpec: Border.controlSpec("focus", root.urgent, Color.accent)
        opacity: root.fixAsk && !(root.phone && root.phone.rootAsk) ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: (root.fixAsk ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
        MouseArea { anchors.fill: parent }   // the panel under it takes no click
        ProblemBody {
          id: askColumn
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.space(14)
          card: askBox.shown
          notNow: true
          onFix: root.fixAskFix()
          onDismissed: root.closeFixAsk()
        }
      }
      // ---- A window's sound (#129): where an open window's sound plays,
      //      chosen on its tile (the badge, v); its volume here while it
      //      plays here (its own stream, never the device's volume) ----
      BorderSurface {
        id: soundBox
        // Kept while it fades, so the text does not blank mid-fade.
        property var shown: null
        readonly property var card: root.soundCard
        onCardChanged: if (card) shown = card
        z: 12
        anchors.centerIn: parent
        width: Math.min(parent.width - Style.space(32), Style.space(420))
        height: soundColumn.implicitHeight + Style.space(28)
        radius: Style.cornerRadius
        color: root.bar ? root.bar.background : Color.background
        borderSpec: Border.controlSpec("focus", root.foreground, Color.accent)
        opacity: root.soundTarget && !(root.phone && root.phone.rootAsk) ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: (root.soundTarget ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
        MouseArea { anchors.fill: parent }   // the panel under it takes no click

        Column {
          id: soundColumn
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.space(14)
          spacing: Style.space(8)
          Text {
            width: parent.width
            textFormat: Text.PlainText
            elide: Text.ElideRight
            text: soundBox.shown ? soundBox.shown.title : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
          }
          Row {
            spacing: Style.space(4)
            Repeater {
              model: soundBox.shown ? soundBox.shown.options : []
              Button {
                required property var modelData
                required property int index
                text: modelData.label
                iconText: modelData.glyph
                tooltipText: modelData.hint
                selected: modelData.selected
                hasCursor: root.soundCursor === index
                enabled: modelData.enabled
                opacity: modelData.enabled ? 1 : 0.45
                bordered: true
                foreground: root.foreground
                fontFamily: root.fontFamily
                fontSize: Style.font.bodySmall
                onHovered: function(on) { if (on && modelData.enabled) root.hoverTake(function() { root.soundCursor = index }) }
                onClicked: root.chooseSound(modelData.key)
              }
            }
          }
          Text {
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            text: soundBox.shown ? soundBox.shown.line : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
          // Its volume here: the window's own stream, as Omarchy's volume
          // controls set a stream.
          RowLayout {
            visible: !!soundBox.shown && soundBox.shown.volume
            width: parent.width
            spacing: Style.space(8)
            PanelActionButton {
              iconText: soundBox.shown && (soundBox.shown.muted || soundBox.shown.level <= 0.001) ? Model.GLYPH.volumeOff : Model.GLYPH.volume
              tooltipText: Model.keyTip(soundBox.shown && soundBox.shown.muted ? "Unmute it here" : "Mute it here", "mute")
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: root.soundMute()
            }
            PanelSlider {
              id: windowVolume
              Layout.fillWidth: true
              bar: root.bar
              minimum: 0
              maximum: 1
              step: 0.05
              value: soundBox.shown ? soundBox.shown.level : 0
              onReleased: function(v) { root.soundVolume(v) }
            }
            Text {
              textFormat: Text.PlainText
              Layout.preferredWidth: Style.space(34)
              horizontalAlignment: Text.AlignRight
              text: Math.round((windowVolume.dragging ? windowVolume.liveValue : windowVolume.value) * 100) + "%"
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }
          }
          Text {
            visible: text !== ""
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            text: soundBox.shown ? [soundBox.shown.output, soundBox.shown.note].filter(function(s) { return s }).join(" · ") : ""
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Row {
            anchors.right: parent.right
            Button {
              text: "Done"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: root.closeSoundCard()
            }
          }
        }
      }

      // ---- A password, only for what is shown: why, and every action that
      //      runs with it; Continue brings the prompt, Cancel or Esc does not ----
      BorderSurface {
        id: rootCard
        readonly property var plan: root.phone ? root.phone.rootAsk : null
        property var shown: null
        onPlanChanged: if (plan) shown = plan
        z: 12
        x: (parent.width - width) / 2
        // Centred on the panel, kept inside the screen and off the bar, as
        // KeyboardPanel keeps its card: the panel of the first run is small,
        // and the card must not take its height from it (#716).
        readonly property real screenHeight: Window.height > 0 ? Window.height : parent.height
        readonly property real roomTop: panel.barPos === "top" ? panel.barThickness + panel.gap : panel.margin
        readonly property real roomBottom: screenHeight - (panel.barPos === "bottom" ? panel.barThickness + panel.gap : panel.margin)
        y: Math.min(Math.max((parent.height - height) / 2, roomTop - parent.mapToItem(null, 0, 0).y),
                    roomBottom - height - parent.mapToItem(null, 0, 0).y)
        width: Math.min(parent.width - Style.space(32), Style.space(440))
        height: rootColumn.implicitHeight + Style.space(28)
        readonly property real listRoom: Math.max(Style.space(60), Math.min(screenHeight * 0.8, roomBottom - roomTop) - Style.space(28) - rootColumn.fixedHeight)
        radius: Style.cornerRadius
        color: root.bar ? root.bar.background : Color.background
        borderSpec: Border.controlSpec("focus", root.foreground, Color.accent)
        opacity: plan ? 1 : 0
        visible: opacity > 0.01
        Behavior on opacity { NumberAnimation { duration: (rootCard.plan ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
        MouseArea { anchors.fill: parent }   // the panel under it takes no click

        Column {
          id: rootColumn
          // All but the list of actions: the heading, the reason and the
          // buttons stay in view while a long list scrolls.
          readonly property real fixedHeight: rootTitle.height + rootWhy.height + rootFooter.height + rootButtons.height + 4 * spacing
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: Style.space(14)
          spacing: Style.space(8)
          Text {
            id: rootTitle
            width: parent.width
            textFormat: Text.PlainText
            text: "Your password, for this only"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
          }
          Text {
            id: rootWhy
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            text: rootCard.shown ? rootCard.shown.why : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
          Flickable {
            width: parent.width
            height: Math.min(rootActions.implicitHeight, rootCard.listRoom)
            contentHeight: rootActions.implicitHeight
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            ScrollBar.vertical: ScrollBar { policy: ScrollBar.AsNeeded }
            Column {
              id: rootActions
              width: parent.width
              spacing: Style.space(8)
              Repeater {
                model: rootCard.shown ? rootCard.shown.actions : []
                Text {
                  required property string modelData
                  width: rootActions.width
                  textFormat: Text.PlainText
                  wrapMode: Text.Wrap
                  text: "• " + modelData
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
              }
            }
          }
          Text {
            id: rootFooter
            width: parent.width
            textFormat: Text.PlainText
            wrapMode: Text.WordWrap
            text: rootCard.shown && rootCard.shown.footer ? rootCard.shown.footer : "Nothing else runs with it. The system asks for the password next."
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
          Row {
            id: rootButtons
            anchors.right: parent.right
            spacing: Style.space(6)
            Button {
              text: "Cancel"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: if (root.phone) root.phone.cancelRoot()
            }
            Button {
              text: "Continue"
              bordered: true
              selected: true
              tooltipText: "Asks for your password, for the actions above only"
              foreground: root.foreground
              fontFamily: root.fontFamily
              fontSize: Style.font.bodySmall
              onClicked: if (root.phone) root.phone.confirmRoot()
            }
          }
        }
      }

      BorderSurface {
        id: toast
        property string shownText: ""
        property bool shownFailed: false
        readonly property bool showing: root.toastText !== ""
        onShowingChanged: if (showing) { shownText = root.toastText; shownFailed = root.toastFailed }
        Connections {
          target: root
          function onToastTextChanged() { if (root.toastText !== "") { toast.shownText = root.toastText; toast.shownFailed = root.toastFailed } }
        }

        z: 10
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: Style.space(8) + (showing ? 0 : -Style.space(10))
        width: Math.min(parent.width - Style.space(32), toastLabel.implicitWidth + Style.space(28))
        height: toastLabel.implicitHeight + Style.space(14)
        radius: Style.cornerRadius
        color: root.bar ? root.bar.background : Color.background
        borderSpec: Border.controlSpec(shownFailed ? "focus" : "normal", shownFailed ? root.urgent : root.foreground, Color.accent)
        opacity: showing ? 1 : 0
        visible: opacity > 0.01

        Behavior on opacity { NumberAnimation { duration: (toast.showing ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
        Behavior on anchors.bottomMargin { NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }

        Text {
          id: toastLabel
          anchors.centerIn: parent
          width: Math.min(implicitWidth, toast.parent ? toast.parent.width - Style.space(60) : implicitWidth)
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: toast.shownText
          color: toast.shownFailed ? root.urgent : root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
      }

      // The screen opening: in the card as it becomes the window, the device
      // and a ring until the window takes its place.
      Column {
        anchors.centerIn: parent
        width: parent.width - 2 * root.pageGutter
        spacing: Style.space(10)
        opacity: root.screenOpening ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: (root.screenOpening ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
        Text {
          textFormat: Text.PlainText
          anchors.horizontalCenter: parent.horizontalCenter
          text: Model.GLYPH.screen
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.icon * 2
        }
        Text {
          anchors.horizontalCenter: parent.horizontalCenter
          width: parent.width
          horizontalAlignment: Text.AlignHCenter
          wrapMode: Text.WordWrap
          textFormat: Text.PlainText
          text: root.screenOpening ? "Connecting to " + root.screenOpening.name + "…" : ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
        }
        Text {
          textFormat: Text.PlainText
          anchors.horizontalCenter: parent.horizontalCenter
          text: "\u{F0996}"
          color: Qt.darker(root.foreground, 1.55)
          font.family: root.fontFamily
          font.pixelSize: Style.font.icon
          RotationAnimator on rotation { from: 0; to: 360; duration: Model.MOTION.inMs * 4 * root.motion; loops: Animation.Infinite; running: root.onScreen && !!root.screenOpening }
        }
      }
      // Tips: a section of its own at the foot of the waiting card, one tip
      // each opening, up long enough to be read (Model.tipReadMs).
      Rectangle {
        id: tipBox
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.bottom: parent.bottom
        anchors.margins: root.pageGutter
        height: tipColumn.implicitHeight + 2 * Style.space(12)
        radius: Style.cornerRadius
        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.06)
        border.width: 1
        border.color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.12)
        opacity: root.screenOpening && root.screenOpening.tip ? 1 : 0
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: (root.screenOpening ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
        Column {
          id: tipColumn
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.verticalCenter: parent.verticalCenter
          anchors.leftMargin: Style.space(14)
          anchors.rightMargin: Style.space(14)
          spacing: Style.space(6)
          Row {
            spacing: Style.space(6)
            Text {
              textFormat: Text.PlainText
              anchors.verticalCenter: parent.verticalCenter
              text: Model.GLYPH.tip
              color: Color.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }
            PanelSectionHeader {
              anchors.verticalCenter: parent.verticalCenter
              text: "TIP"
              foreground: root.foreground
              fontFamily: root.fontFamily
            }
          }
          Text {
            width: parent.width
            wrapMode: Text.WordWrap
            textFormat: Text.PlainText
            text: root.screenOpening && root.screenOpening.tip ? root.screenOpening.tip : ""
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            lineHeight: 1.15
          }
        }
      }

      Flickable {
        id: panelFlick
        WheelGlide { flickable: panelFlick; motion: root.motion }
        anchors.fill: parent
        // The screen opening: the page gives way to the waiting window.
        opacity: root.screenOpening ? 0 : 1
        visible: opacity > 0
        Behavior on opacity { NumberAnimation { duration: (root.screenOpening ? Model.MOTION.outMs : Model.MOTION.inMs) * root.motion; easing.type: Easing.OutCubic } }
        contentWidth: width
        contentHeight: column.implicitHeight
        clip: true
        boundsBehavior: Flickable.StopAtBounds
        flickableDirection: Flickable.VerticalFlick
        interactive: contentHeight > height
        ScrollBar.vertical: ScrollBar { id: pageScrollBar; policy: ScrollBar.AsNeeded }
        // A long page (All apps, Settings, a full main page): back to its
        // top. Messages and Contacts fit the card and carry their own.
        JumpButton {
          id: pageJump
          flickable: panelFlick
          edge: "top"
          label: root.showAppsPage ? "All apps" : (root.showSettings ? "Settings" : "Top")
          tooltipText: "Back to the top"
          allowed: root.settled && !root.editing
          foreground: root.foreground
          background: root.bar ? root.bar.background : Color.background
          fontFamily: root.fontFamily
          motion: root.motion
        }
        // Right-click anywhere on the main page opens its menu; other buttons
        // pass through to the page.
        MouseArea {
          x: column.x
          width: column.width
          height: column.height
          z: 50
          enabled: root.showMain && !root.editing
          acceptedButtons: Qt.RightButton
          // A MouseArea claims the arrow from the start; this one covers the
          // page, so it gives the cursor back to the controls under it.
          cursorShape: undefined
          onClicked: function(m) { var p = mapToItem(keyCatcher, m.x, m.y); root.openPageMenu(p.x, p.y) }
        }

        Column {
          id: column
          // Inside the page margins (pageGutter), on every page.
          x: root.pageGutter
          // Laid out at the card's final width while the card itself is still
          // animating, so the page never re-flows during a page change.
          width: panelFlick.width + (root.targetCardWidth - root.cardWidth) - 2 * root.pageGutter
          spacing: Style.space(12)

          // ---- Preview: says the phone is a demo, with the way back ----
          // Leaving with Back to setup, it stays until the page change's
          // midpoint, fading with the old page, then folds away with the
          // panel's resize: closing at the click moved the page under it.
          FoldBody {
            id: previewStrip
            property bool held: false
            open: (!!root.phone && root.phone.preview) || held
            motion: root.motion
            animate: root.settled
            BorderSurface {
              id: previewStripCard
              width: parent.width
              implicitHeight: previewRow.implicitHeight + Style.space(14)
              radius: Style.cornerRadius
              color: Style.selectedFillFor(root.foreground, Color.accent)
              borderSpec: Border.controlSpec("hover-cursor", root.foreground, Color.accent)
              RowLayout {
                id: previewRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(12)
                anchors.rightMargin: Style.space(8)
                spacing: Style.space(10)
                Text {
                  textFormat: Text.PlainText
                  text: Model.GLYPH.devices
                  color: Color.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.icon
                }
                ColumnLayout {
                  Layout.fillWidth: true
                  spacing: Style.space(1)
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: "Demo: set up KDE Connect to see your phone"
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                    font.bold: true
                    wrapMode: Text.WordWrap
                  }
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    text: "Made-up data; nothing here reaches a device"
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    wrapMode: Text.WordWrap
                  }
                }
                Button {
                  text: "Back to setup"
                  bordered: true
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  onClicked: root.backToSetup()
                }
              }
            }
          }

          // ---- The pairing card: a device asking to pair, at the top, above
          //      the tabs (it is about all devices, not the one viewed),
          //      pushing everything down until it is answered. It grows in
          //      and out at the plugin's pace (FoldBody), never jumps ----
          FoldBody {
            open: pairCard.showing
            motion: root.motion
            animate: root.settled
            BorderSurface {
              id: pairCard
              // Kept while it fades out, so the text does not blank mid-fade.
              property var shown: null
              readonly property var request: root.phone ? root.phone.pairingRequest : null
              readonly property bool showing: !!request && root.showMain
              onRequestChanged: if (request) shown = request
              Component.onCompleted: if (request) shown = request
              readonly property bool waiting: !!shown && !!root.phone
                && (root.phone.isBusy("accept:" + shown.id) || root.phone.isBusy("reject:" + shown.id))

              width: parent.width
              height: pairRow.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: root.bar ? root.bar.background : Color.background
              borderSpec: Border.controlSpec("focus", root.foreground, Color.accent)


              // Clicks on the card stay on the card.
              MouseArea { anchors.fill: parent }

              // The same pattern as the pop-up (PairingPopup): the device and
              // what it asks; then the key and the answer on one row.
              RowLayout {
                id: pairRow
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(14)
                anchors.rightMargin: Style.space(12)
                spacing: Style.space(14)

                Text {
                  textFormat: Text.PlainText
                  text: Model.deviceGlyph(pairCard.shown)
                  color: Color.accent
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.display
                  Layout.alignment: Qt.AlignTop
                  Layout.topMargin: Style.space(2)
                }
                ColumnLayout {
                  Layout.fillWidth: true
                  spacing: Style.space(8)
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    text: (pairCard.shown ? Model.deviceLabel(pairCard.shown) : "") + " wants to pair"
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    font.bold: true
                  }
                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(8)
                    PairingKey {
                      Layout.fillWidth: true
                      Layout.alignment: Qt.AlignBottom
                      key: pairCard.shown ? String(pairCard.shown.verificationKey || "") : ""
                      caption: "check it matches"
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                    }
                    Item { Layout.fillWidth: true; visible: !pairCard.shown || !pairCard.shown.verificationKey }
                    Button {
                      Layout.alignment: Qt.AlignBottom
                      text: pairCard.waiting ? "Waiting…" : "Accept"
                      bordered: true
                      enabled: !pairCard.waiting
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      fontSize: Style.font.bodySmall
                      onClicked: if (root.phone && pairCard.shown) root.phone.acceptPairing(pairCard.shown.id)
                    }
                    Button {
                      Layout.alignment: Qt.AlignBottom
                      text: "Reject"
                      enabled: !pairCard.waiting
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      fontSize: Style.font.bodySmall
                      onClicked: if (root.phone && pairCard.shown) root.phone.rejectPairing(pairCard.shown.id)
                    }
                  }
                }
              }
            }
          }

          // ---- The call card: a device ringing, a call going on (through
          //      Bluetooth, #59), or a call missed, at the top above the
          //      tabs (it may be about any device), pushing everything down
          //      while it lasts; it grows in and out ----
          FoldBody {
            open: callCard.showing
            motion: root.motion
            animate: root.settled
            BorderSurface {
              id: callCard
              // Kept while it closes, so the text does not blank mid-fold.
              property var shown: null
              readonly property bool showing: !!root.call && root.showMain
              readonly property bool ringing: !!shown && shown.state === "ringing"
              readonly property bool onCall: !!shown && shown.here && root.callReady
                && (shown.state === "active" || shown.state === "held" || shown.state === "dialing")
              Connections {
                target: root
                function onCallChanged() { if (root.call) callCard.shown = root.call }
              }
              Component.onCompleted: if (root.call) shown = root.call
              width: parent.width
              height: callBody.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: root.bar ? root.bar.background : Color.background
              borderSpec: Border.controlSpec(ringing || onCall ? "focus" : "normal", root.foreground, Color.accent)

              // Clicks on the card stay on the card.
              MouseArea { anchors.fill: parent }

              Column {
                id: callBody
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.verticalCenter: parent.verticalCenter
                anchors.leftMargin: Style.space(12)
                anchors.rightMargin: Style.space(8)
                spacing: Style.space(8)

                RowLayout {
                  id: callRow
                  width: parent.width
                  spacing: Style.space(10)

                  // Ringing: the handset and its waves, moving on the ring beat.
                  RingingPhone {
                    visible: callCard.ringing
                    ringing: callCard.ringing && callCard.showing && root.opened
                    color: Color.accent
                    fontFamily: root.fontFamily
                    size: Style.font.display
                    motion: root.motion
                    Layout.alignment: Qt.AlignVCenter
                  }
                  Text {
                    visible: !callCard.ringing
                    textFormat: Text.PlainText
                    text: !callCard.shown ? "" : callCard.shown.state === "missed" ? Model.GLYPH.callMissed
                      : callCard.shown.state === "held" ? Model.GLYPH.callHold : Model.GLYPH.callRing
                    color: !callCard.shown ? root.dim : callCard.shown.state === "missed" ? root.urgent
                      : callCard.shown.state === "ended" ? root.dim : Color.accent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.display
                    Layout.alignment: Qt.AlignVCenter
                  }

                  Column {
                    Layout.fillWidth: true
                    Layout.alignment: Qt.AlignVCenter
                    spacing: Style.space(2)
                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      // With several devices, which one it came to.
                      text: Model.callHeading(callCard.shown, root.callNow)
                        + (root.manyDevices && root.callDevice ? " · " + Model.deviceTitle(root.callDevice, root.callProfile).toUpperCase() : "")
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: callCard.shown ? callCard.shown.who : ""
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      font.bold: true
                    }
                    Text {
                      width: parent.width
                      visible: text !== ""
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      // The number, and where the call's audio is.
                      text: !callCard.shown ? "" : [callCard.shown.detail,
                        callCard.onCall ? (callCard.shown.audio === "here" ? "Audio here" : callCard.shown.audio === "pending" ? "Audio coming here…"
                                           : "Audio on " + Model.deviceTitle(root.callDevice, root.callProfile)) : ""]
                        .filter(function(t) { return t }).join(" · ")
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                    }
                  }

                  // Ringing: answer here, on the device, or decline. On a
                  // call: the microphone, the audio, the keypad, hang up.
                  // Without Bluetooth: text back, call back on the device.
                  Repeater {
                    model: root.callButtons
                    PanelActionButton {
                      required property var modelData
                      iconText: modelData.glyph
                      tooltipText: modelData.label
                      foreground: modelData.kind === "answer" ? Color.accent : modelData.kind === "end" ? root.urgent
                        : modelData.kind === "on" ? Color.accent : root.foreground
                      fontFamily: root.fontFamily
                      onClicked: root.callPress(modelData.key, true)
                    }
                  }
                }

                // A missed call while Calls here is not set up (#271): one
                // line and its button under the buttons, which do not move.
                // Its height is the button's, whatever it shows, and it
                // folds away once Calls here is on or declined.
                FoldBody {
                  open: !!root.callOffer && callCard.showing
                  motion: root.motion
                  animate: root.settled
                  RowLayout {
                    id: offerRow
                    width: parent.width
                    spacing: Style.space(8)
                    readonly property var offer: root.callOffer
                    property var shown: null
                    onOfferChanged: if (offer) shown = offer
                    Component.onCompleted: if (offer) shown = offer
                    readonly property bool working: !!root.phone && root.phone.isBusy("feature:callsHere")
                    WaitRing {
                      visible: !!offerRow.shown && offerRow.shown.waiting
                      running: visible
                      color: root.dim
                      size: Math.round(Style.font.caption * 0.9)
                      Layout.alignment: Qt.AlignVCenter
                    }
                    Text {
                      Layout.fillWidth: true
                      Layout.alignment: Qt.AlignVCenter
                      textFormat: Text.PlainText
                      elide: Text.ElideRight
                      text: offerRow.shown ? offerRow.shown.text : ""
                      color: offerRow.shown && offerRow.shown.kind === "failed" ? root.urgent : root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                    Button {
                      readonly property bool active: !!offerRow.shown && offerRow.shown.action !== ""
                      Layout.maximumWidth: active ? implicitWidth : 0
                      opacity: active ? 1 : 0
                      enabled: active && !offerRow.working
                      text: offerRow.working ? "Working…" : (offerRow.shown ? offerRow.shown.label : "")
                      bordered: true
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      fontSize: Style.font.caption
                      onClicked: root.callOfferPress(offerRow.shown.action)
                    }
                    Button {
                      text: "No thanks"
                      tooltipText: "Turns Calls here off for " + Model.deviceLabel(root.callDevice)
                      foreground: root.dim
                      fontFamily: root.fontFamily
                      fontSize: Style.font.caption
                      onClicked: root.callOfferPress("none")
                    }
                  }
                }

                // A second call: waiting while this one goes on, or on hold.
                RowLayout {
                  visible: callCard.onCall && !!callCard.shown.other
                  width: parent.width
                  spacing: Style.space(8)
                  Text {
                    Layout.fillWidth: true
                    textFormat: Text.PlainText
                    elide: Text.ElideRight
                    text: Model.otherCallLine(callCard.shown)
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                  Repeater {
                    model: callCard.onCall ? Model.otherCallActions(callCard.shown) : []
                    PanelActionButton {
                      required property var modelData
                      iconText: modelData.glyph
                      tooltipText: modelData.label
                      foreground: modelData.kind === "answer" ? Color.accent : modelData.kind === "end" ? root.urgent : root.foreground
                      fontFamily: root.fontFamily
                      onClicked: root.callPress(modelData.key, true)
                    }
                  }
                }

                // The call's volume here (the device's hands-free level),
                // where the user left it.
                RowLayout {
                  visible: callCard.onCall && callCard.shown.audio === "here"
                  width: parent.width
                  spacing: Style.space(8)
                  Text {
                    textFormat: Text.PlainText
                    text: Model.GLYPH.volume
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.icon
                  }
                  PanelSlider {
                    id: callVolumeSlider
                    Layout.fillWidth: true
                    bar: root.bar
                    minimum: 0
                    maximum: 15
                    step: 1
                    integer: true
                    value: root.callVolume >= 0 ? root.callVolume : (callCard.shown ? callCard.shown.speaker || 0 : 0)
                    onReleased: function(v) { root.setCallVolume(v) }
                  }
                }

                // The keypad: tones for menus and codes, sent as pressed.
                Grid {
                  visible: callCard.onCall && root.callKeypad
                  anchors.horizontalCenter: parent.horizontalCenter
                  columns: 3
                  spacing: Style.space(6)
                  Repeater {
                    model: ["1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"]
                    PanelActionButton {
                      required property string modelData
                      iconText: modelData
                      tooltipText: "Tone " + modelData
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      onClicked: if (root.phone && callCard.shown) root.phone.callAction("tones", callCard.shown, modelData)
                    }
                  }
                }
              }
            }
          }

          // ---- Tabs: one per device, only with two or more. Main page,
          //      messages, and a device's settings page (to the next
          //      device's, without going back) ----
          Item {
            id: tabBox
            readonly property bool onSettings: root.tabsOnSettings
            visible: root.manyDevices && (!root.showSettings || onSettings)
            width: parent.width
            height: visible ? tabRow.implicitHeight : 0

          // Settings for all devices sits on the devices' own line, at its
          // end (as a phone picker and its settings do): the header below
          // is only the viewed device's. With one device there is no tab
          // row, and the gear stays in the header.
          PanelActionButton {
            id: tabsGear
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            visible: root.showMain
            iconText: Model.GLYPH.settings
            tooltipText: Model.keyTip(root.settingsIssues > 0 ? "Settings · " + Model.problemsLine(root.allProblems) : "Settings", "settings")
            foreground: root.foreground
            fontFamily: root.fontFamily
            onClicked: root.openSettings()
            GearDot { visible: root.settingsIssues > 0 }
          }

          Flickable {
            id: tabStrip
            anchors.left: parent.left
            anchors.top: parent.top
            anchors.bottom: parent.bottom
            anchors.right: tabsGear.visible ? tabsGear.left : parent.right
            anchors.rightMargin: tabsGear.visible ? Style.space(6) : 0
            contentWidth: tabRow.implicitWidth
            contentHeight: tabRow.implicitHeight
            clip: true
            interactive: contentWidth > width
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.HorizontalFlick
            // More tabs to either side (the arrows show then).
            readonly property bool moreLeft: contentX > 1
            readonly property bool moreRight: contentX + width < contentWidth - 1

            // Glides to a place at the plugin's pace.
            NumberAnimation { id: tabGlide; target: tabStrip; property: "contentX"; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
            function glideTo(x) {
              tabGlide.stop()
              tabGlide.to = Math.max(0, Math.min(contentWidth - width, x))
              tabGlide.start()
            }
            // One step: most of a row's width, so a tab cut at the edge comes
            // fully into view.
            function page(dir) { glideTo(contentX + dir * width * 0.7) }

            // The wheel (either direction) scrolls the row sideways.
            WheelHandler {
              target: null
              acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
              onWheel: function(event) {
                var d = event.angleDelta.x !== 0 ? event.angleDelta.x : event.angleDelta.y
                if (tabStrip.contentWidth > tabStrip.width) tabStrip.glideTo(tabStrip.contentX - d)
              }
            }

            Row {
              id: tabRow
              spacing: Style.space(4)
              Repeater {
                id: tabRepeater
                model: root.tabDevices
                Button {
                  id: tab
                  required property var modelData
                  required property int index
                  readonly property int deviceIndex: {
                    var list = root.phone ? root.phone.ordered : []
                    for (var i = 0; i < list.length; i++) if (list[i].id === modelData.id) return i
                    return 0
                  }
                  readonly property var tabProfile: root.phone ? Model.resolveProfile(root.phone.profiles, modelData, deviceIndex === 0) : null
                  readonly property var st: root.phone && root.phone.deviceStates[modelData.id] ? root.phone.deviceStates[modelData.id] : ({})
                  readonly property var news: Model.attention(modelData, tabProfile, st)
                  readonly property bool current: tabBox.onSettings ? !!root.scopeDevice && root.scopeDevice.id === modelData.id
                    : !!root.device && root.device.id === modelData.id
                  iconText: Model.deviceIcon(modelData, tabProfile)
                  // Its marks: a low battery in its own glyph after the name;
                  // the count is the bar's bubble on its icon (CountBubble),
                  // never a number beside a name that may end in one.
                  text: Model.deviceTitle(modelData, tabProfile)
                    + (news.lowBattery ? " " + String.fromCodePoint(0xF0083) : "")
                  leftAlign: true
                  TextMetrics {
                    id: tabIconMetrics
                    font.family: tab.fontFamily
                    font.pixelSize: tab.iconSize
                    text: tab.iconText
                  }
                  CountBubble {
                    count: tab.news.notifications
                    fontFamily: tab.fontFamily
                    height: Math.max(9, Math.round(tab.iconSize * 0.72))
                    x: tab._reservedContentLeftInset + tabIconMetrics.advanceWidth - width * 0.55
                    y: tab.height / 2 - tabIconMetrics.height / 2 - height * 0.2
                  }
                  selected: current
                  bordered: true
                  // Dimmed while away, and on the Messages page for a device
                  // without text messages (switchDevice says why).
                  readonly property bool textless: (root.showMessages && !root.hasTexts(modelData)) || (root.showContacts && !root.hasCards(modelData))
                  opacity: (modelData.reachable === true || !!root.hereOnlyLines[String(modelData.id)]) && !textless ? 1 : 0.5
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  iconSize: Style.font.body
                  tooltipText: tab.moving ? "" : textless ? Model.deviceLabel(modelData) + (root.showContacts ? " does not share its contacts" : " has no text messages")
                    : Model.deviceLabel(modelData) + " · " + (modelData.reachable === true ? Model.metaLine(root.snapshot, modelData, root.lowPercent) : (root.hereOnlyLines[String(modelData.id)] || "Away"))
                  onClicked: tabBox.onSettings ? root.openScope(String(modelData.id)) : root.switchDevice(modelData.id)
                  onCurrentChanged: if (current) tabStrip.showTab(tab)

                  // Drag a tab sideways to move its device in the order (a
                  // click still selects it: the drag starts past a threshold).
                  // The others slide aside; it glides in on release (Reorder).
                  readonly property bool moving: tabOrder.from === tab.index
                  transform: ReorderShift { order: tabOrder; index: tab.index }
                  z: moving ? 5 : 0
                  // Solid while dragged, so the tab it passes over never shows
                  // through; otherwise the kit's own fills (hover, selected).
                  color: tab.moving ? Qt.tint(root.bar ? root.bar.background : Color.background, Style.hoverFillFor(root.foreground, Color.accent))
                    : hot ? Style.hoverFillFor(root.foreground, Color.accent)
                    : selected ? Style.selectedFillFor(root.foreground, Color.accent) : "transparent"
                  DragHandler {
                    id: tabDrag
                    target: null
                    yAxis.enabled: false
                    grabPermissions: PointerHandler.CanTakeOverFromAnything
                    onTranslationChanged: if (active) tabOrder.dragTo(translation.x)
                    onActiveChanged: {
                      if (active) tabOrder.begin(tab.index, tab.width)
                      else tabOrder.release()
                    }
                  }
                }
              }
            }

            // Keeps the selected tab in view when the row scrolls, clear of
            // the arrows.
            function showTab(item) {
              if (!item) return
              var pad = tabArrowWidth
              if (item.x - pad < contentX) glideTo(item.x - pad)
              else if (item.x + item.width + pad > contentX + width) glideTo(item.x + item.width + pad - width)
            }
            readonly property real tabArrowWidth: Style.space(28)

            // The tabs' order, moved by dragging a tab (sideways).
            Reorder {
              id: tabOrder
              axis: "x"
              count: root.tabDevices.length
              gap: tabRow.spacing
              motion: root.motion
              extentOf: function(i) { var t = tabRepeater.itemAt(i); return t ? t.width : 0 }
              onMoved: function(a, b) { root.dropTab(a, b) }
            }
          }

          // The arrows: at an edge with more tabs beyond it, over a fade into
          // the panel, so a cut tab reads as "more this way".
          component TabArrow: Item {
            id: arrow
            property int dir: 1
            property bool shown: false
            width: tabStrip.tabArrowWidth + Style.space(12)
            height: parent.height
            opacity: shown ? 1 : 0
            visible: opacity > 0.01
            Behavior on opacity { NumberAnimation { duration: (arrow.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
            Rectangle {
              anchors.fill: parent
              gradient: Gradient {
                orientation: Gradient.Horizontal
                GradientStop { position: 0; color: arrow.dir > 0 ? "transparent" : (root.bar ? root.bar.background : Color.background) }
                GradientStop { position: 0.45; color: root.bar ? root.bar.background : Color.background }
                GradientStop { position: 1; color: arrow.dir > 0 ? (root.bar ? root.bar.background : Color.background) : "transparent" }
              }
              rotation: 0
            }
            PanelActionButton {
              anchors.verticalCenter: parent.verticalCenter
              anchors.right: arrow.dir > 0 ? parent.right : undefined
              anchors.left: arrow.dir < 0 ? parent.left : undefined
              iconText: arrow.dir > 0 ? Model.GLYPH.right : Model.GLYPH.left
              tooltipText: arrow.dir > 0 ? "More devices" : "Back"
              foreground: root.foreground
              fontFamily: root.fontFamily
              onClicked: tabStrip.page(arrow.dir)
            }
          }
          TabArrow { dir: -1; shown: tabStrip.moreLeft; anchors.left: tabStrip.left }
          TabArrow { dir: 1; shown: tabStrip.moreRight; anchors.right: tabStrip.right }
          }

          PanelHero {
            id: hero
            width: parent.width
            // The pointer on the header reveals ✎ (edit this page).
            HoverHandler { id: heroHover }
            // Nickname, then the full name when they differ.
            title: {
              if (!root.heroDevice) return "Devices"
              var nick = root.heroProfile ? root.heroProfile.nickname : ""
              return nick && nick !== root.heroDevice.name ? nick + " · " + root.heroDevice.name : String(root.heroDevice.name || "")
            }
            // On a device's page the title already names it.
            meta: root.showSettings ? (root.screenId !== "" ? "Screen and apps" : root.reachId !== "" ? "From anywhere" : root.settingsScope === "connection" ? "Diagnostics · this computer" : root.settingsScope === "addDevice" ? "Add a device"
                : root.settingsScope === "ready" ? "Getting ready"
                : root.settingsScope === "defaults" && !root.editingDevice ? "Settings · For all devices"
                : root.editingDevice ? (root.pairedDevices.length === 1 ? "Settings" : "Settings · This device")
                : "Settings · " + (root.pairedDevices.length === 1 ? "1 device" : root.pairedDevices.length + " devices"))
              : root.showAppsPage ? (root.allApps.length > 0 ? "All apps · " + root.allApps.length : "All apps")
              : root.showContacts ? (root.contacts && root.contacts.ready ? "Contacts · " + root.contacts.cards.length : "Contacts")
              : (root.showMessages ? (root.sms && root.sms.ready ? "Messages · " + root.sms.threads.count + " conversations" : "Messages")
              : !root.reachable && root.device && root.hereOnlyLines[String(root.device.id)] ? root.hereOnlyLines[String(root.device.id)]
              : Model.metaLine(root.snapshot, root.device, root.lowPercent))
            foreground: root.foreground
            fontFamily: root.fontFamily
            iconOpacity: root.heroNeutral || (root.heroDevice && (root.heroDevice.reachable === true || !!root.hereOnlyLines[String(root.heroDevice.id)])) ? 1.0 : 0.45
            iconComponent: Component {
              Text {
                textFormat: Text.PlainText
                text: root.heroNeutral ? Model.GLYPH.devices : Model.deviceIcon(root.heroDevice, root.heroProfile)
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.display
                // The page open is one a problem affects.
                GearDot { visible: root.pageMarked }
              }
            }
            // Edit this page (✎, then ✓ Done), and the gear (only while there
            // is no tab row to carry it) or the back arrow on other pages.
            trailingControl: Component {
              Row {
                spacing: Style.space(2)
                // ✎ shows only while the pointer is on the header (or while
                // editing, as ✓): no noise at rest. It keeps its room either
                // way, so the gear beside it never moves.
                PanelActionButton {
                  visible: root.showMain && !!root.device
                  opacity: root.editing || heroHover.hovered ? 1 : 0
                  enabled: opacity > 0.5
                  Behavior on opacity { NumberAnimation { duration: (heroHover.hovered || root.editing ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
                  iconText: root.editing ? Model.GLYPH.check : Model.GLYPH.edit
                  tooltipText: root.editing ? Model.keyTip("Done: keep the changes", "edit") + "; Esc undoes them" : Model.keyTip("Edit this page", "edit")
                  foreground: root.editing ? Color.accent : root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.toggleEditing()
                }
                // Home, from two pages deep: left of the back arrow, which
                // stays where it is. It fades in and out; it takes no room
                // while absent.
                PanelActionButton {
                  opacity: root.homeVisible ? 1 : 0
                  visible: opacity > 0
                  enabled: root.homeVisible
                  Behavior on opacity { NumberAnimation { duration: (root.homeVisible ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
                  iconText: Model.GLYPH.home
                  tooltipText: Model.keyTip("Home", "home")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.goHome()
                }
                PanelActionButton {
                  visible: !(root.showMain && root.manyDevices) && root.backVisible
                  iconText: root.showMain ? Model.GLYPH.settings : Model.GLYPH.back
                  tooltipText: !root.showMain ? Model.keyTip(root.backTip, "back") : Model.keyTip(root.settingsIssues > 0 ? "Settings · " + Model.problemsLine(root.allProblems) : "Settings", "settings")
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  onClicked: root.headerButton()
                  GearDot { visible: root.showMain && root.settingsIssues > 0 }
                }
              }
            }
          }

          // Everything below the header is one page, and changing page is an
          // animation: the old page slides out and fades, the page (and, for
          // messages, the panel size) swaps while nothing is visible, and the
          // new one slides in. See pageSwap.
          Item {
            id: pageHost
            property real slide: 0
            // The keyboard cursor of the main page and Settings: one
            // highlight behind the page, sliding to the row, tile or card
            // that holds it (CursorStop). Messages has its own.
            CursorGlide {
              shown: root.cursorActive && !root.showMessages && !root.showContacts
              motion: root.motion
              foreground: root.foreground
              Component.onCompleted: root.cursorGlide = this
            }
            // Where a group's Open landed, when it is a page: the whole page.
            PlaceFlash {
              id: pageMark
              anchors.fill: parent
              z: 40
              motion: root.motion
              accent: Color.accent
            }
            readonly property real dpr: QW.Screen.devicePixelRatio > 0 ? QW.Screen.devicePixelRatio : 1
            width: parent.width
            height: pageColumn.implicitHeight
            implicitHeight: pageColumn.implicitHeight

            Column {
              id: pageColumn
              x: pageHost.slide
              width: parent.width
              spacing: Style.space(12)
              // ---- Something needs the user (Model.settingsProblems): one
              //      card, always right under the header, whichever feature
              //      failed. It closes (✕) until something new needs you;
              //      the dots on what it affects stay ----
              // It folds in at the plugin's pace: the first reading comes a
              // moment after the panel opens.
              FoldBody {
                id: problemCardBody
                open: root.showMain && !root.editing && root.cardShown
                motion: root.motion
                animate: root.settled
                Rectangle {
                  width: pageColumn.width
                  implicitHeight: cardContent.implicitHeight + Style.space(14)
                  radius: Style.cornerRadius
                  color: Qt.alpha(root.urgent, 0.06)
                  border.width: 1
                  border.color: Qt.alpha(root.urgent, 0.55)
                  ProblemBody {
                    id: cardContent
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.leftMargin: Style.space(8)
                    anchors.rightMargin: Style.space(8)
                    card: root.shownProblemCard
                    // Room for the ✕ beside the first line.
                    titleRoom: Style.space(26)
                    onFix: root.fixProblem(card.problem, null)
                  }
                  PanelActionButton {
                    anchors.top: parent.top
                    anchors.right: parent.right
                    anchors.topMargin: Style.space(2)
                    anchors.rightMargin: Style.space(4)
                    iconText: Model.GLYPH.close
                    tooltipText: "Close (it comes back when something new needs you; the dots and the cog's dot stay)"
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    onClicked: root.closeProblemCard()
                  }
                }
              }
              // ---- Editing: the device's chip in the Omarchy bar, as tiles: drag
              //      the chosen ones, click to add or take one away. The pill
              //      in the bar changes as they do: it is the preview ----
              FoldBody {
                id: barEdit
                open: root.editing && root.showMain
                motion: root.motion
                animate: root.settled
                spacing: Style.space(8)

                // Lined up with the section bars below: the chip's glyph
                // where their grips are (the bar is not a section; it does
                // not move).
                RowLayout {
                  x: Style.space(8)
                  width: parent.width - Style.space(16)
                  spacing: Style.space(10)
                  Text {
                    textFormat: Text.PlainText
                    Layout.alignment: Qt.AlignVCenter
                    text: Model.deviceIcon(root.device, root.profile)
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                  }
                Column {
                  Layout.fillWidth: true
                  spacing: Style.space(1)
                  Text {
                    textFormat: Text.PlainText
                    text: "BAR"
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    font.bold: true
                  }
                  Text {
                    width: parent.width
                    textFormat: Text.PlainText
                    text: "What its chip shows beside the glyph, in order"
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                    elide: Text.ElideRight
                  }
                }
                }

                // The chip, drawn a little larger than in the bar: its glyph
                // (it does not move), then one cell per indicator as the bar
                // shows it, the chosen ones in order, a divider, the rest.
                BorderSurface {
                  width: parent.width
                  implicitHeight: flagsRow.y + flagsRow.height + Style.space(6)
                  radius: Style.cornerRadius
                  color: "transparent"
                  borderSpec: Border.controlSpec("normal", root.foreground, Color.accent)

                  Text {
                    id: chipGlyph
                    textFormat: Text.PlainText
                    x: Style.space(10)
                    y: barGrid.y + Style.space(3)
                    text: Model.deviceIcon(root.device, root.profile)
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body + 2
                  }

                  Grid {
                    id: barGrid
                    x: chipGlyph.x + chipGlyph.implicitWidth + Style.space(8)
                    y: Style.space(5)
                    width: parent.width - x - Style.space(6)
                    columns: 7
                    spacing: Style.space(2)
                    readonly property real cellWidth: (width - spacing * (columns - 1)) / columns

                    Reorder {
                      id: barMove
                      columns: barGrid.columns
                      cellWidth: barGrid.cellWidth
                      cellHeight: barGrid.children.length > 1 ? barGrid.children[1].height : 0
                      gap: barGrid.spacing
                      count: root.barOrder.length
                      motion: root.motion
                      onMoved: function(a, b) {
                        root.persistProfile({ barIndicators: Model.moveShortcut(root.barOrder, root.barOrder[a], b - a) })
                      }
                    }

                    Repeater {
                      model: root.editing ? Model.editBarTiles(root.barOrder) : []
                      BarTile {
                        required property var modelData
                        width: barGrid.cellWidth
                        tile: modelData
                      }
                    }
                  }

                  // Between what the chip shows and what it could.
                  Rectangle {
                    readonly property int shown: root.barOrder.length
                    visible: shown > 0 && shown < 7
                    x: barGrid.x + shown * (barGrid.cellWidth + barGrid.spacing) - barGrid.spacing / 2 - width / 2
                    y: barGrid.y + Style.space(2)
                    width: 1
                    height: barGrid.height - Style.space(4)
                    color: root.dim
                    opacity: 0.5
                  }

                  // Under a rule, inside the box: how the chip behaves. Compact,
                  // so they read as the bar's, not as sections of their own.
                  Rectangle {
                    id: flagsRule
                    x: Style.space(8)
                    y: barGrid.y + barGrid.height + Style.space(5)
                    width: parent.width - Style.space(16)
                    height: 1
                    color: root.dim
                    opacity: 0.3
                  }
                  RowLayout {
                    id: flagsRow
                    x: Style.space(10)
                    y: flagsRule.y + Style.space(5)
                    width: parent.width - Style.space(20)
                    spacing: Style.space(16)
                    Repeater {
                      model: [
                        { key: "batteryLowOnly", label: "Battery only when low", hint: "Off, the battery and its % always show" },
                        { key: "showCalls", label: "Calls", hint: "A ringing phone on the chip while it rings, and the call card" }
                      ]
                      RowLayout {
                        id: flagItem
                        required property var modelData
                        spacing: Style.space(8)
                        Text {
                          textFormat: Text.PlainText
                          text: flagItem.modelData.label
                          color: root.foreground
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          MouseArea {
                            id: flagMouse
                            anchors.fill: parent
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: root.toggleBarFlagOnPage(flagItem.modelData.key)
                          }
                          PanelToolTip {
                            visible: flagMouse.containsMouse
                            text: flagItem.modelData.hint
                          }
                        }
                        ToggleSwitch {
                          checked: root.profile[flagItem.modelData.key] === true
                          cursorRing: false
                          foreground: root.foreground
                          onToggled: root.toggleBarFlagOnPage(flagItem.modelData.key)
                        }
                      }
                    }
                    Item { Layout.fillWidth: true }
                  }
                }

              }

              // ---- The sections, in the order chosen in settings. They are fixed
              //      items placed by that order, so a new order rebuilds
              //      nothing: the media cards and a half-typed text keep their state ----
              Item {
                id: sectionsBox
                readonly property var items: ({ actions: actionsColumn, apps: appsColumn, media: mediaColumn, notifications: notificationsColumn, photos: photosColumn, received: receivedSection })
                readonly property real gap: Style.space(12)
                function topOf(key) {
                  var y = 0
                  for (var i = 0; i < root.drawnSections.length; i++) {
                    var k = root.drawnSections[i]
                    if (k === key) return y
                    y += items[k].height + gap
                  }
                  return 0
                }
                visible: root.showMain && root.drawnSections.length > 0
                width: parent.width

                // Where a group's Open landed, marked for a moment.
                PlaceFlash {
                  id: sectionMark
                  z: 40
                  motion: root.motion
                  accent: Color.accent
                  readonly property var item: root.markedSection !== "" ? sectionsBox.items[root.markedSection] : null
                  x: -Style.space(6)
                  width: parent.width + Style.space(12)
                  y: (root.markedSection !== "" ? sectionsBox.topOf(root.markedSection) : 0) - Style.space(4)
                  height: (item ? item.height : 0) + Style.space(8)
                }

                // Editing: the sections' order, moved by their grips (Reorder).
                Reorder {
                  id: sectionMove
                  count: root.editing ? root.drawnSections.length : 0
                  gap: sectionsBox.gap
                  motion: root.motion
                  extentOf: function(i) { var k = root.drawnSections[i]; return sectionsBox.items[k] ? sectionsBox.items[k].height : 0 }
                  onMoved: function(a, b) {
                    var key = root.drawnSections[a]
                    root.persistProfile({ sectionOrder: Model.moveTo(Model.visibleSections(root.sectionOrder), key, root.drawnSections[b]) })
                  }
                }
                height: {
                  var h = 0
                  for (var i = 0; i < root.drawnSections.length; i++) h += items[root.drawnSections[i]].height + (i > 0 ? gap : 0)
                  return h
                }
                implicitHeight: height

                // ---- Shortcuts: up to four per row, in the order chosen in settings.
                //      Folded, a row of icons in the header that still work ----
                Column {
                  id: actionsColumn
                  y: sectionsBox.topOf("actions")
                  transform: ReorderShift { order: sectionMove; index: root.editing ? root.drawnSections.indexOf("actions") : -1 }
                  z: sectionMove.from >= 0 && sectionMove.from === root.drawnSections.indexOf("actions") ? 10 : 0
                  visible: root.showMain && root.drawnSections.indexOf("actions") >= 0
                  width: parent.width
                  spacing: Style.space(8)

                  PanelSeparator { visible: root.separatedAbove("actions"); foreground: root.foreground }

                  EditBar { section: "actions"; item: actionsColumn }

                  RowLayout {
                    visible: !root.editing
                    width: parent.width
                    spacing: Style.space(4)

                    FoldToggle {
                      Layout.fillWidth: true
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      motion: root.motion
                      animate: root.settled
                      title: "SHORTCUTS"
                      folded: root.isCollapsed("actions")
                      marked: root.isCollapsed("actions") && root.actions.some(function(t) { return root.marks.shortcuts[t.key] === true })
                      urgent: root.urgent
                      onToggled: root.toggleCollapsed("actions")
                    }

                    Row {
                      id: actionsFoldedRow
                      // Folded, it fades in as the summary does (FoldToggle), at the
                      // panel's pace; open, it fades out.
                      readonly property bool shown: root.isCollapsed("actions")
                      opacity: shown ? 1 : 0
                      visible: opacity > 0
                      Behavior on opacity { enabled: root.settled; NumberAnimation { duration: (actionsFoldedRow.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
                      Layout.alignment: Qt.AlignVCenter
                      spacing: Style.space(2)

                      Repeater {
                        model: root.actions
                        PanelActionButton {
                          required property var modelData
                          required property int index
                          iconText: modelData.glyph
                          tooltipText: root.actionOn(modelData.key) ? modelData.label + " (open)" : Model.keyTip(modelData.label, modelData.key === "messages" ? "messages" : "")
                          size: Style.space(22)
                          foreground: root.actionOn(modelData.key) ? Color.accent : root.foreground
                          fontFamily: root.fontFamily
                          enabled: modelData.enabled === true
                          hasCursor: root.cursorActive && root.focusSection === "actions" && root.actionIndex === index
                          onHovered: function(on) { if (on) root.hoverTake(function() { root.cursorActive = true; root.focusSection = "actions"; root.actionIndex = index }) }
                          onClicked: root.runAction(modelData.key, true)
                          GearDot { visible: root.marks.shortcuts[modelData.key] === true }
                        }
                      }
                    }
                  }

                  FoldBody {
                    motion: root.motion
                    animate: root.settled
                    open: !root.isCollapsed("actions") && !root.editing

                    Grid {
                      id: actionGrid
                      width: parent.width
                      columns: root.actionColumns
                      spacing: Style.space(8)

                      Repeater {
                        model: root.actions
                        ActionTile {
                          required property var modelData
                          required property int index
                          width: (actionGrid.width - actionGrid.spacing * (root.actionColumns - 1)) / root.actionColumns
                          action: modelData
                          tileIndex: index
                        }
                      }
                    }
                  }

                  // ---- Editing: every shortcut; drag the chosen ones, click to
                  //      add or take one away ----
                  FoldBody {
                    motion: root.motion
                    animate: root.settled
                    open: root.editing

                    Grid {
                      id: editGrid
                      width: parent.width
                      columns: 4
                      spacing: Style.space(8)
                      readonly property real cellWidth: (width - spacing * (columns - 1)) / columns

                      Reorder {
                        id: tileMove
                        columns: editGrid.columns
                        cellWidth: editGrid.cellWidth
                        cellHeight: editGrid.children.length > 1 ? editGrid.children[1].height : 0
                        gap: editGrid.spacing
                        count: root.shownShortcutOrder.length
                        motion: root.motion
                        onMoved: function(a, b) {
                          root.persistProfile({ shortcuts: Model.moveTo(root.shortcutOrder, root.shownShortcutOrder[a], root.shownShortcutOrder[b]) })
                        }
                      }

                      Repeater {
                        model: root.editing ? Model.editShortcutTiles(root.shownShortcutOrder, root.can, root.screenOn) : []
                        EditTile {
                          required property var modelData
                          width: editGrid.cellWidth
                          tile: modelData
                          order: tileMove
                          onToggle: function(key) { root.toggleShortcutOnPage(key) }
                        }
                      }
                    }
                  }

                  // ---- Send text: typed text or a link, or a ping carrying it.
                  //      Outside the fold, so the folded icon opens it too ----
                  FoldBody {
                    id: composerBody
                    open: root.composing
                    motion: root.motion
                    animate: root.settled
                    spacing: Style.space(4)

                    RowLayout {
                      width: parent.width
                      spacing: Style.space(6)

                      PanelField {
                        id: composerField
                        Layout.fillWidth: true
                        placeholderText: "Text or a link for " + Model.deviceLabel(root.device)
                        foreground: root.foreground
                        font.family: root.fontFamily
                        onActiveFocusChanged: root.composerFocused = activeFocus
                        // Esc closes it; the text stays for next time.
                        onSteppedOut: root.closeComposer()
                        // Enter is taken here, not in onAccepted: TextInput passes
                        // it on, and the key catcher would run the tile again.
                        Keys.onPressed: function(event) {
                          if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter) return
                          event.accepted = true
                          var ping = (event.modifiers & Qt.ControlModifier) !== 0
                          if (!ping || root.can.ping === true) root.sendComposed(ping)
                        }
                      }
                      PanelActionButton {
                        visible: root.can.ping === true
                        iconText: Model.GLYPH.wave
                        tooltipText: "Ping with this message (Ctrl+Enter)"
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        enabled: composerField.text.trim() !== ""
                        onClicked: root.sendComposed(true)
                      }
                      PanelActionButton {
                        iconText: Model.GLYPH.send
                        tooltipText: (Model.linkFor(composerField.text) !== "" ? "Send the link, to open there" : "Put it on its clipboard") + " (Enter)"
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        enabled: composerField.text.trim() !== ""
                        onClicked: root.sendComposed(false)
                      }
                    }

                    Text {
                      width: parent.width
                      textFormat: Text.PlainText
                      wrapMode: Text.WordWrap
                      text: Model.composerHint(composerField.text, root.device, root.can.ping === true)
                      color: root.dim
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                    }
                  }
                }

                // ---- Apps (#116): the pinned apps, then the recently opened, each
                //      opening in a window here; All apps for the rest. Folded,
                //      the same apps as small icons that still open ----
                Column {
                  id: appsColumn
                  y: sectionsBox.topOf("apps")
                  transform: ReorderShift { order: sectionMove; index: root.editing ? root.drawnSections.indexOf("apps") : -1 }
                  z: sectionMove.from >= 0 && sectionMove.from === root.drawnSections.indexOf("apps") ? 10 : 0
                  visible: root.showMain && root.drawnSections.indexOf("apps") >= 0
                  width: parent.width
                  spacing: Style.space(8)

                  PanelSeparator { visible: root.separatedAbove("apps"); foreground: root.foreground }

                  EditBar { section: "apps"; item: appsColumn }

                  RowLayout {
                    id: appsHeaderRow
                    visible: !root.editing
                    width: parent.width
                    spacing: Style.space(4)
                    // The folded icons' room: the header less its title (the
                    // chevron, the title and FoldToggle's margins after each)
                    // and a gap. Measured from the text: the toggle's own
                    // width counts its summary's room too.
                    TextMetrics { id: appsChevron; font.family: root.fontFamily; font.pixelSize: Style.font.caption; text: Model.GLYPH.chevronRight }
                    TextMetrics { id: appsTitle; font.family: root.fontFamily; font.pixelSize: Style.font.caption; font.bold: true; text: "APPS" }
                    Binding {
                      target: root
                      property: "appsFoldedWidth"
                      value: appsHeaderRow.width - (appsChevron.advanceWidth + Style.space(6) + appsTitle.advanceWidth + Style.space(10))
                        - appsHeaderRow.spacing - Style.space(4)
                    }

                    FoldToggle {
                      id: appsFold
                      Layout.fillWidth: true
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      motion: root.motion
                      animate: root.settled
                      title: "APPS"
                      folded: root.isCollapsed("apps")
                      marked: root.marks.sections["apps"] === true
                      urgent: root.urgent
                      // Folded, the icons say it (as folded Shortcuts); the
                      // count only while there are none to show.
                      summary: root.sectionApps.length > 0 ? "" : Model.appsSummary(root.allApps, root.pinnedApps)
                      onToggled: root.toggleCollapsed("apps")
                    }

                    Row {
                      id: appsFoldedRow
                      // Folded, it fades in as the summary does (FoldToggle), at the
                      // panel's pace; open, it fades out.
                      readonly property bool shown: root.isCollapsed("apps")
                      opacity: shown ? 1 : 0
                      visible: opacity > 0
                      Behavior on opacity { enabled: root.settled; NumberAnimation { duration: (appsFoldedRow.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
                      Layout.alignment: Qt.AlignVCenter
                      spacing: Style.space(4)
                      Repeater {
                        model: root.sectionRows.pinned.slice(0, root.foldedPinned)
                        AppTile {
                          required property var modelData
                          required property int index
                          compact: true
                          width: implicitWidth
                          height: implicitHeight
                          iconSize: Style.space(18)
                          canPin: false
                          app: modelData
                          working: root.appWorking(modelData)
                          // Only folded: the open section's own tiles hold the cursor then.
                          here: root.isCollapsed("apps") && root.cursorActive && root.focusSection === "apps" && root.appIndex === index
                          glide: root.cursorGlide
                          motion: root.motion
                          foreground: root.foreground
                          fontFamily: root.fontFamily
                          onActivated: function(pop) { root.openApp(modelData, pop) }
                          onHovered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "apps"; root.appIndex = index })
                        }
                      }
                      // Between the pinned and the recent ones, while both are there.
                      Rectangle {
                        visible: root.foldedPinned > 0 && root.foldedRecent > 0
                        anchors.verticalCenter: parent.verticalCenter
                        width: 1
                        height: Style.space(18)
                        color: Qt.rgba(root.foreground.r, root.foreground.g, root.foreground.b, 0.25)
                      }
                      Repeater {
                        model: root.sectionRows.recent.slice(0, root.foldedRecent)
                        AppTile {
                          required property var modelData
                          required property int index
                          compact: true
                          width: implicitWidth
                          height: implicitHeight
                          iconSize: Style.space(18)
                          canPin: false
                          app: modelData
                          working: root.appWorking(modelData)
                          // Only folded: the open section's own tiles hold the cursor then.
                          here: root.isCollapsed("apps") && root.cursorActive && root.focusSection === "apps" && root.appIndex === root.sectionRows.pinned.length + index
                          glide: root.cursorGlide
                          motion: root.motion
                          foreground: root.foreground
                          fontFamily: root.fontFamily
                          onActivated: function(pop) { root.openApp(modelData, pop) }
                          onHovered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "apps"; root.appIndex = root.sectionRows.pinned.length + index })
                        }
                      }
                      // All apps, always last: the same place whatever the row holds.
                      AppTile {
                        compact: true
                        width: implicitWidth
                        height: implicitHeight
                        iconSize: Style.space(18)
                        canPin: false
                        app: ({ name: "All apps", glyph: Model.GLYPH.apps, icon: "" })
                        here: root.isCollapsed("apps") && root.cursorActive && root.focusSection === "apps" && root.appIndex === root.sectionApps.length
                        glide: root.cursorGlide
                        motion: root.motion
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        onActivated: root.openAppsView()
                        onHovered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "apps"; root.appIndex = root.sectionApps.length })
                      }
                    }
                  }

                  SectionNote { note: root.editing ? null : root.sectionNotes.apps; width: parent.width }

                  FoldBody {
                    motion: root.motion
                    animate: root.settled
                    open: !root.isCollapsed("apps") && !root.editing
                    spacing: Style.space(6)

                    // Nothing pinned or opened yet: what goes here, and All apps.
                    Row {
                      visible: root.sectionRows.pinned.length === 0 && root.sectionRows.recent.length === 0
                      width: parent.width
                      readonly property real cell: width / root.appColumns
                      Text {
                        width: parent.width - parent.cell
                        height: hintAll.implicitHeight
                        verticalAlignment: Text.AlignVCenter
                        leftPadding: Style.space(6)
                        textFormat: Text.PlainText
                        wrapMode: Text.WordWrap
                        text: "The apps you open show here, each in a window of its own. Pin the ones you use from All apps (a)."
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                      AppTile {
                        id: hintAll
                        width: parent.cell
                        canPin: false
                        app: ({ name: "All apps", glyph: Model.GLYPH.apps, icon: "" })
                        here: parent.visible && root.cursorActive && root.focusSection === "apps" && root.appIndex === 0
                        glide: root.cursorGlide
                        motion: root.motion
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        onActivated: root.openAppsView()
                        onHovered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "apps"; root.appIndex = 0 })
                      }
                    }

                    PanelSectionHeader {
                      visible: root.sectionRows.pinned.length > 0
                      text: "PINNED"
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                    }
                    AppPinRow {
                      id: sectionPins
                      visible: root.sectionRows.pinned.length > 0
                      width: parent.width
                      z: moving ? 2 : 0
                      apps: root.sectionRows.pinned
                      columns: root.appColumns
                      animate: root.settled
                      allTile: true
                      // The All apps tile is the section's last stop.
                      cursorAt: !(root.cursorActive && root.focusSection === "apps") ? -1
                        : (root.appIndex === root.sectionApps.length ? root.sectionRows.pinned.length : (root.appIndex < root.sectionRows.pinned.length ? root.appIndex : -1))
                      glide: root.cursorGlide
                      motion: root.motion
                      isWorking: function(app) { return root.appWorking(app) }
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      onActivated: function(app, pop) { root.openApp(app, pop) }
                      onHovered: function(i) { root.hoverTake(function() { root.cursorActive = true; root.focusSection = "apps"; root.appIndex = i === root.sectionRows.pinned.length ? root.sectionApps.length : i }) }
                      onReordered: function(a, b) { root.movePinned(a, b) }
                      onPinRequested: function(app, at) { root.pinAppAt(app, at) }
                      onUnpinRequested: function(app) { root.pinApp(app, false) }
                      onSoundRequested: function(app) { root.openSoundCard(app) }
                      onAllRequested: root.openAppsView()
                    }

                    PanelSectionHeader {
                      visible: root.sectionRows.recent.length > 0
                      text: "RECENT"
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                    }
                    Row {
                      id: recentRow
                      visible: root.sectionRows.recent.length > 0
                      width: parent.width
                      readonly property real cell: width / root.appColumns
                      readonly property int base: root.sectionRows.pinned.length
                      // One that goes (pinned, ✕): the rest slide over.
                      move: Transition {
                        enabled: root.settled
                        NumberAnimation { properties: "x,y"; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
                      }
                      KeyedApps { id: recentModel; apps: root.sectionRows.recent }
                      Repeater {
                        model: recentModel
                        AppTile {
                          id: recentTile
                          required property string json
                          required property int index
                          readonly property var modelData: JSON.parse(json)
                          width: recentRow.cell
                          z: dragging ? 10 : 0
                          transform: Translate {
                            x: recentTile.followX
                            y: recentTile.followY
                            Behavior on x { enabled: !recentTile.dragging; NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }
                            Behavior on y { enabled: !recentTile.dragging; NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }
                          }
                          app: modelData
                          working: root.appWorking(modelData)
                          here: root.cursorActive && root.focusSection === "apps" && root.appIndex === recentRow.base + index
                          glide: root.cursorGlide
                          motion: root.motion
                          foreground: root.foreground
                          fontFamily: root.fontFamily
                          // Up into PINNED, where it is dropped (only while that row shows).
                          dragEnabled: root.sectionRows.pinned.length > 0
                          followsPointer: true
                          onDragMoved: function(dx, dy, at) { sectionPins.externalMove(modelData, at) }
                          onDragEnded: function(at) { sectionPins.externalDrop(modelData, at) }
                          onActivated: function(pop) { root.openApp(modelData, pop) }
                          onSoundRequested: root.openSoundCard(modelData)
                          onPinToggled: root.pinApp(modelData, true)
                          canForget: true
                          onForgetRequested: root.forgetApp(modelData)
                          onHovered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "apps"; root.appIndex = recentRow.base + index })
                        }
                      }
                      // All apps ends this row only while nothing is pinned (else PINNED's).
                      AppTile {
                        visible: root.sectionRows.pinned.length === 0
                        width: recentRow.cell
                        canPin: false
                        app: ({ name: "All apps", glyph: Model.GLYPH.apps, icon: "" })
                        here: visible && root.cursorActive && root.focusSection === "apps" && root.appIndex === root.sectionApps.length
                        glide: root.cursorGlide
                        motion: root.motion
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        onActivated: root.openAppsView()
                        onHovered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "apps"; root.appIndex = root.sectionApps.length })
                      }
                    }
                  }
                }

                // ---- What the phone is playing: the active player's card; the rest
                //      are a carousel away (arrows, dots, sideways swipe, drag, h/l) ----
                Column {
                  id: mediaColumn
                  y: sectionsBox.topOf("media")
                  transform: ReorderShift { order: sectionMove; index: root.editing ? root.drawnSections.indexOf("media") : -1 }
                  z: sectionMove.from >= 0 && sectionMove.from === root.drawnSections.indexOf("media") ? 10 : 0
                  visible: root.showMain && root.drawnSections.indexOf("media") >= 0
                  width: parent.width
                  spacing: Style.space(8)

                  PanelSeparator { visible: root.separatedAbove("media"); foreground: root.foreground }

                  EditBar { section: "media"; item: mediaColumn }

                  RowLayout {
                    visible: !root.editing
                    width: parent.width
                    spacing: Style.space(4)

                    FoldToggle {

                      foreground: root.foreground

                      fontFamily: root.fontFamily

                      motion: root.motion

                      animate: root.settled
                      Layout.fillWidth: true
                      title: "NOW PLAYING"
                      folded: root.isCollapsed("media")
                      marked: root.marks.sections["media"] === true
                      urgent: root.urgent
                      summary: root.shownPlayerObject
                        ? Model.mediaSummary(root.shownPlayerObject.trackTitle, root.shownPlayerObject.trackArtist,
                            Model.playerApp(root.shownPlayerObject.identity, root.device ? root.device.name : ""))
                        : ""
                      thumb: root.shownPlayerObject && root.shownPlayerObject.trackArtUrl && root.phone ? root.phone.artFor(root.shownPlayerObject.trackArtUrl) : ""
                      onToggled: root.toggleCollapsed("media")
                    }

                    // Folded, the line keeps a play/pause for the shown player.
                    PanelActionButton {
                      id: mediaFoldedPlay
                      // Folded, it fades in as the summary does (FoldToggle), at the
                      // panel's pace; open, it fades out.
                      readonly property bool shown: root.isCollapsed("media") && !!root.shownPlayerObject
                      opacity: shown ? 1 : 0
                      visible: opacity > 0
                      Behavior on opacity { enabled: root.settled; NumberAnimation { duration: (mediaFoldedPlay.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
                      Layout.alignment: Qt.AlignVCenter
                      iconText: root.shownPlayerObject && root.shownPlayerObject.isPlaying ? Model.GLYPH.pause : Model.GLYPH.play
                      tooltipText: root.shownPlayerObject && root.shownPlayerObject.isPlaying ? "Pause" : "Play"
                      size: Style.space(22)
                      foreground: root.foreground
                      fontFamily: root.fontFamily
                      onClicked: if (root.phone) root.phone.mediaAction("PlayPause", root.shownPlayerObject)
                    }

                    Row {
                      visible: root.players.length > 1 && !root.isCollapsed("media")
                      spacing: Style.space(4)
                      Layout.alignment: Qt.AlignVCenter

                      PanelActionButton {
                        anchors.verticalCenter: parent.verticalCenter
                        iconText: Model.GLYPH.left
                        tooltipText: Model.keyTip("Previous player", "prevPlayer")
                        size: Style.space(22)
                        fontSize: Style.font.body
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        enabled: root.shownPlayer > 0
                        onClicked: root.showPlayer(root.shownPlayer - 1)
                      }

                      Row {
                        anchors.verticalCenter: parent.verticalCenter
                        spacing: Style.space(5)

                        Repeater {
                          model: root.players.length
                          Rectangle {
                            required property int index
                            anchors.verticalCenter: parent.verticalCenter
                            width: index === root.shownPlayer ? Style.space(14) : Style.space(6)
                            height: Style.space(6)
                            radius: height / 2
                            color: index === root.shownPlayer ? root.foreground : root.dim
                            Behavior on width { enabled: root.settled; NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }

                            MouseArea {
                              anchors.fill: parent
                              anchors.margins: -Style.space(4)
                              cursorShape: Qt.PointingHandCursor
                              onClicked: root.showPlayer(parent.index)
                            }
                          }
                        }
                      }

                      PanelActionButton {
                        anchors.verticalCenter: parent.verticalCenter
                        iconText: Model.GLYPH.right
                        tooltipText: Model.keyTip("Next player", "nextPlayer")
                        size: Style.space(22)
                        fontSize: Style.font.body
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        enabled: root.shownPlayer < root.players.length - 1
                        onClicked: root.showPlayer(root.shownPlayer + 1)
                      }
                    }
                  }

                  FoldBody {

                    motion: root.motion

                    animate: root.settled
                    open: !root.isCollapsed("media") && !root.editing
                    spacing: Style.space(8)

                    // One card wide; the strip of all cards slides behind it.
                    Item {
                      id: carouselBox
                      width: parent.width
                      readonly property var shownCard: cardRepeater.count > root.shownPlayer ? cardRepeater.itemAt(root.shownPlayer) : null
                      height: shownCard ? shownCard.implicitHeight : 0
                      clip: true
                      Behavior on height { enabled: root.settled; NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }

                      Row {
                        id: cardStrip
                        spacing: Style.space(16)
                        x: -root.shownPlayer * (carouselBox.width + spacing) + root.swipeOffset
                        Behavior on x {
                          enabled: !root.swiping && root.settled
                          NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
                        }

                        Repeater {
                          id: cardRepeater
                          model: root.players
                          MediaCard {
                            required property var modelData
                            required property int index
                            width: carouselBox.width
                            player: modelData
                            cardIndex: index
                          }
                        }
                      }

                      // A sideways two-finger swipe (horizontal wheel) pages the
                      // carousel. Vertical wheel is refused so it still scrolls the panel.
                      MouseArea {
                        anchors.fill: parent
                        acceptedButtons: Qt.NoButton
                        // Over the cards: the cursor stays the buttons' own.
                        cursorShape: undefined
                        property real pending: 0
                        onWheel: function(wheel) {
                          var dx = wheel.angleDelta.x
                          if (Math.abs(dx) <= Math.abs(wheel.angleDelta.y) || root.players.length < 2) { wheel.accepted = false; return }
                          wheel.accepted = true
                          if (swipeCooldown.running) return
                          pending += dx
                          if (Math.abs(pending) >= 90) {
                            root.showPlayer(root.shownPlayer + (pending < 0 ? 1 : -1))
                            pending = 0
                            swipeCooldown.restart()
                          }
                        }
                        Timer { id: swipeCooldown; interval: 450 }
                      }
                    }

                    // The phone has one media volume, whichever app is playing.
                    RowLayout {
                      visible: !!root.volumePlayer
                      width: parent.width
                      spacing: Style.space(8)

                      PanelActionButton {
                        iconText: root.shownVolume <= 0.001 ? Model.GLYPH.volumeOff : Model.GLYPH.volume
                        tooltipText: (root.shownVolume <= 0.001 ? "Unmute " : "Mute ") + Model.deviceLabel(root.device)
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        onClicked: root.toggleMute()
                      }
                      PanelSlider {
                        id: volumeSlider
                        Layout.fillWidth: true
                        bar: root.bar
                        minimum: 0
                        maximum: 1
                        step: 0.05
                        value: root.shownVolume
                        onReleased: function(v) { root.setVolumeWish(v) }
                      }
                      Text {
                        textFormat: Text.PlainText
                        Layout.preferredWidth: Style.space(34)
                        horizontalAlignment: Text.AlignRight
                        text: Math.round((volumeSlider.dragging ? volumeSlider.liveValue : volumeSlider.value) * 100) + "%"
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                    }
                  }
                }

                // ---- The phone's notifications ----
                Column {
                  id: notificationsColumn
                  y: sectionsBox.topOf("notifications")
                  // Folding closed when its last notification went (see shownNotes).
                  height: root.notesClosing ? 0 : implicitHeight
                  clip: root.notesClosing
                  Behavior on height { enabled: root.notesClosing; NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }
                  transform: ReorderShift { order: sectionMove; index: root.editing ? root.drawnSections.indexOf("notifications") : -1 }
                  z: sectionMove.from >= 0 && sectionMove.from === root.drawnSections.indexOf("notifications") ? 10 : 0
                  visible: root.showMain && root.drawnSections.indexOf("notifications") >= 0
                  width: parent.width
                  spacing: Style.space(8)

                  PanelSeparator { visible: root.separatedAbove("notifications"); foreground: root.foreground }

                  EditBar { section: "notifications"; item: notificationsColumn }

                  RowLayout {
                    visible: !root.editing
                    width: parent.width
                    spacing: Style.space(4)

                    FoldToggle {

                      foreground: root.foreground

                      fontFamily: root.fontFamily

                      motion: root.motion

                      animate: root.settled
                      Layout.fillWidth: true
                      title: root.shownNotes.length > 0 ? "NOTIFICATIONS · " + root.shownNotes.length : "NOTIFICATIONS"
                      folded: root.isCollapsed("notifications")
                      marked: root.marks.sections["notifications"] === true
                      urgent: root.urgent
                      summary: Model.notificationsSummary(root.shownNotes)
                      onToggled: root.toggleCollapsed("notifications")
                    }

                    // Dismiss all: open, it fades in as the rows do; folded,
                    // it fades out with them. Its room stays in the row while
                    // any note can be dismissed, so the title and the summary
                    // never move as it fades.
                    WaitButton {
                      id: notesDismissAll
                      readonly property bool shown: !root.isCollapsed("notifications") && root.dismissableNotes.length > 0
                      opacity: shown ? 1 : 0
                      visible: root.dismissableNotes.length > 0 || opacity > 0
                      Behavior on opacity { enabled: root.settled; NumberAnimation { duration: (notesDismissAll.shown ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
                      Layout.alignment: Qt.AlignVCenter
                      // In the rows' ✕ column: a row's buttons sit inside its right margin.
                      Layout.rightMargin: Style.space(6)
                      size: Style.space(22)
                      glyph: Model.GLYPH.clearAll
                      waiting: root.dismissingAll
                      motion: root.motion
                      tooltipText: root.dismissingAll ? "Dismissing on " + Model.deviceLabel(root.device) : Model.keyTip("Dismiss all on " + Model.deviceLabel(root.device), "dismissAll")
                      foreground: root.foreground
                      hoverColor: root.urgent
                      fontFamily: root.fontFamily
                      enabled: shown && !!root.phone && !root.dismissingAll
                      onClicked: root.phone.dismissAll()
                    }
                  }

                  SectionNote { note: root.editing ? null : root.sectionNotes.notifications; width: parent.width }

                  FoldBody {

                    motion: root.motion

                    animate: root.settled
                    open: !root.isCollapsed("notifications") && !root.editing
                    spacing: Style.space(8)

                    Column {
                      id: notifColumn
                      width: parent.width
                      spacing: Style.space(4)
                      opacity: root.notesFading ? 0 : 1
                      Behavior on opacity { NumberAnimation { duration: Model.MOTION.outMs * root.motion; easing.type: Easing.OutCubic } }

                      Repeater {
                        model: root.notifGroups
                        NotificationGroup {
                          required property var modelData
                          required property int index
                          width: notifColumn.width
                          group: modelData
                          base: root.notifBases[index] || 0
                        }
                      }
                    }
                  }
                }

                // ---- Gallery: the newest photos and videos on the device
                //      (click opens; copy, save, drag), and a link per folder
                //      for all of them in the file manager ----
                Column {
                  id: photosColumn
                  y: sectionsBox.topOf("photos")
                  // Folding closed when its last photos went (see shownPhotos).
                  height: root.photosClosing ? 0 : implicitHeight
                  clip: root.photosClosing
                  Behavior on height { enabled: root.photosClosing; NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }
                  transform: ReorderShift { order: sectionMove; index: root.editing ? root.drawnSections.indexOf("photos") : -1 }
                  z: sectionMove.from >= 0 && sectionMove.from === root.drawnSections.indexOf("photos") ? 10 : 0
                  visible: root.showMain && root.drawnSections.indexOf("photos") >= 0
                  width: parent.width
                  spacing: Style.space(8)

                  PanelSeparator { visible: root.separatedAbove("photos"); foreground: root.foreground }

                  EditBar { section: "photos"; item: photosColumn }

                  FoldToggle {
                    visible: !root.editing
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    motion: root.motion
                    animate: root.settled
                    width: parent.width
                    title: "GALLERY"
                    canBusy: true
                    busy: !!root.photoInfo && root.photoInfo.loading === true
                    refreshTip: "Look at the phone again"
                    onRefreshRequested: if (root.phone) root.phone.refreshPhotos(true)
                    folded: root.isCollapsed("photos")
                    marked: root.marks.sections["photos"] === true
                    urgent: root.urgent
                    summary: Model.photosSummary(root.photos)
                    onToggled: root.toggleCollapsed("photos")
                  }

                  FoldBody {
                    motion: root.motion
                    animate: root.settled
                    open: !root.isCollapsed("photos") && !root.editing
                    spacing: Style.space(8)

                    // Photos need sshfs, or the phone's leave to read its storage.
                    RowLayout {
                      visible: root.photosHint
                      width: parent.width
                      spacing: Style.space(10)
                      Text {
                        Layout.fillWidth: true
                        textFormat: Text.PlainText
                        wrapMode: Text.WordWrap
                        // What went wrong, plainly: sshfs missing, or the
                        // storage did not open. KDE Connect's own text is
                        // plumbing; Fix with AI reads it.
                        text: root.photoInfo && root.photoInfo.missing === "sshfs"
                          ? "The gallery of " + Model.deviceLabel(root.device) + " needs sshfs on this computer"
                          : "The gallery could not open the storage of " + Model.deviceLabel(root.device)
                        color: root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                      }
                      Button {
                        visible: !root.photosError
                        readonly property bool installing: !!root.phone && root.phone.setupFixing["sshfs"] === true
                        text: root.photoInfo && root.photoInfo.missing === "sshfs" ? (installing ? "Installing…" : "Install") : "Try again"
                        enabled: !installing
                        tooltipText: root.photoInfo && root.photoInfo.missing === "sshfs" ? "Asks for your password" : (root.photoInfo ? root.photoInfo.error || "" : "")
                        bordered: true
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        fontSize: Style.font.bodySmall
                        onClicked: {
                          if (!root.phone) return
                          if (root.photoInfo && root.photoInfo.missing === "sshfs") root.phone.fixSetup("sshfs")
                          else root.phone.refreshPhotos(true)
                        }
                      }
                      Button {
                        visible: !root.photosError && !!root.photoInfo && root.photoInfo.ok === false && root.photoInfo.missing !== "sshfs"
                        text: "Fix with AI"
                        tooltipText: root.phone && root.phone.agentName ? "Opens " + root.phone.agentName + ", your default coding agent, in a terminal" : "Choose your coding agent first (Omarchy's own choice)"
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        fontSize: Style.font.bodySmall
                        onClicked: root.fixWithAi("gallery", -1)
                      }
                      // A mount left behind clears with KDE Connect's restart
                      // (#98): on a click, no password.
                      Button {
                        visible: !root.photosError && !!root.photoInfo && root.photoInfo.dead === true
                        text: root.phone && root.phone.isBusy("fix:restart") ? "Restarting…" : "Restart KDE Connect"
                        tooltipText: "Its devices reconnect in a few seconds"
                        foreground: root.foreground
                        fontFamily: root.fontFamily
                        fontSize: Style.font.bodySmall
                        onClicked: if (root.phone && root.device) root.phone.runSteps(String(root.device.id), [{ kind: "auto", fix: { verb: "fix", what: "restart" } }], "fix:restart")
                      }
                    }

                    // The tiles are kept, one per photo (photoModel), so a
                    // photo that goes fades out and the rest glide to their
                    // new places, one that comes fades in: at the panel's
                    // pace, and only once the page has settled.
                    GridView {
                      id: photoGrid
                      visible: root.photos.length > 0
                      opacity: root.photosFading ? 0 : 1
                      Behavior on opacity { NumberAnimation { duration: Model.MOTION.outMs * root.motion; easing.type: Easing.OutCubic } }
                      readonly property int columns: root.photoColumns
                      readonly property real spacing: Style.space(6)
                      readonly property real cell: (parent.width - spacing * (columns - 1)) / columns
                      // A cell is a tile and the gap after it; the last gap
                      // falls outside the section.
                      width: parent.width + spacing
                      height: Math.ceil(count / columns) * cellHeight - spacing
                      cellWidth: cell + spacing
                      cellHeight: cell + spacing
                      interactive: false
                      model: photoModel
                      delegate: Item {
                        required property string json
                        required property int index
                        width: photoGrid.cellWidth
                        height: photoGrid.cellHeight
                        PhotoTile {
                          width: photoGrid.cell
                          height: photoGrid.cell
                          photo: JSON.parse(parent.json)
                          place: parent.index
                        }
                      }
                      add: Transition {
                        enabled: root.settled
                        NumberAnimation { property: "opacity"; from: 0; to: 1; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
                      }
                      remove: Transition {
                        enabled: root.settled
                        NumberAnimation { property: "opacity"; to: 0; duration: Model.MOTION.outMs * root.motion; easing.type: Easing.OutCubic }
                      }
                      displaced: Transition {
                        enabled: root.settled
                        NumberAnimation { properties: "x,y"; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
                        NumberAnimation { property: "opacity"; to: 1; duration: Model.MOTION.inMs * root.motion }
                      }
                      move: Transition {
                        enabled: root.settled
                        NumberAnimation { properties: "x,y"; duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic }
                      }
                    }

                    // Everything else: the biggest albums (Camera,
                    // Screenshots, …), wherever this phone keeps them,
                    // opened in the file manager (the storage KDE Connect
                    // mounted). Only from a fresh look: the cached list may
                    // predate the mount. Wider than the panel, they scroll
                    // sideways (the wheel, a swipe or a drag); while they
                    // fit, they sit at the right.
                    Flickable {
                      id: albumStrip
                      width: parent.width
                      height: albumRow.implicitHeight
                      visible: root.photos.length > 0 && !!root.photoInfo && !!root.photoInfo.albums
                        && root.photoInfo.albums.length > 0 && !root.photoInfo.cached
                      contentWidth: Math.max(width, albumRow.implicitWidth)
                      contentHeight: height
                      flickableDirection: Flickable.HorizontalFlick
                      boundsBehavior: Flickable.StopAtBounds
                      interactive: albumRow.implicitWidth > width
                      clip: true
                      Row {
                        id: albumRow
                        x: Math.max(0, albumStrip.width - implicitWidth)
                        spacing: Style.space(4)
                        Repeater {
                          model: root.photoInfo && root.photoInfo.albums ? root.photoInfo.albums : []
                          Button {
                            required property var modelData
                            text: modelData.name
                            iconText: Model.GLYPH.folderOpen
                            tooltipText: modelData.count + " in " + modelData.name + ": opens the album in your file manager"
                            foreground: root.foreground
                            fontFamily: root.fontFamily
                            fontSize: Style.font.bodySmall
                            onClicked: root.openPhotoFolder(modelData.path)
                          }
                        }
                      }
                      // The wheel moves the row while it has more that way;
                      // at an end, the page scrolls as usual. Over the links:
                      // no button taken, and the cursor stays theirs.
                      MouseArea {
                        parent: albumStrip
                        anchors.fill: parent
                        acceptedButtons: Qt.NoButton
                        cursorShape: undefined
                        onWheel: function(wheel) {
                          var d = wheel.pixelDelta.x !== 0 || wheel.pixelDelta.y !== 0
                            ? (wheel.pixelDelta.x !== 0 ? wheel.pixelDelta.x : wheel.pixelDelta.y)
                            : (wheel.angleDelta.x !== 0 ? wheel.angleDelta.x : wheel.angleDelta.y) / 2
                          var most = Math.max(0, albumStrip.contentWidth - albumStrip.width)
                          var x = Math.max(0, Math.min(most, albumStrip.contentX - d))
                          wheel.accepted = albumStrip.interactive && x !== albumStrip.contentX
                          if (wheel.accepted) albumStrip.contentX = x
                        }
                      }
                      NumberAnimation {
                        id: albumGlide
                        target: albumStrip
                        property: "contentX"
                        duration: Model.MOTION.inMs * root.motion
                        easing.type: Easing.OutCubic
                      }
                      function glideAlbums(dir) {
                        var most = Math.max(0, albumStrip.contentWidth - albumStrip.width)
                        albumGlide.stop()
                        albumGlide.to = Math.max(0, Math.min(most, albumStrip.contentX + dir * albumStrip.width * 0.75))
                        albumGlide.start()
                      }
                      // More to either side: the edge fades and an arrow
                      // shows (it moves the row along), so the row reads as
                      // one that goes on even when a link ends at the edge.
                      AlbumEdge { strip: albumStrip; leading: true }
                      AlbumEdge { strip: albumStrip; leading: false }
                    }
                  }
                }

                // ---- Received: the files the device sent (open, show in folder,
                //      forget); gone while there are none ----
                Column {
                  id: receivedSection
                  y: sectionsBox.topOf("received")
                  transform: ReorderShift { order: sectionMove; index: root.editing ? root.drawnSections.indexOf("received") : -1 }
                  z: sectionMove.from >= 0 && sectionMove.from === root.drawnSections.indexOf("received") ? 10 : 0
                  visible: root.showMain && root.drawnSections.indexOf("received") >= 0
                  width: parent.width
                  spacing: Style.space(8)

                  PanelSeparator { visible: root.separatedAbove("received"); foreground: root.foreground }

                  EditBar { section: "received"; item: receivedSection }

                  FoldToggle {
                    visible: !root.editing
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    motion: root.motion
                    animate: root.settled
                    width: parent.width
                    title: "RECEIVED"
                    folded: root.isCollapsed("received")
                    marked: root.marks.sections["received"] === true
                    urgent: root.urgent
                    summary: Model.receivedSummary(root.received)
                    onToggled: root.toggleCollapsed("received")
                  }

                  FoldBody {
                    motion: root.motion
                    animate: root.settled
                    open: !root.isCollapsed("received") && !root.editing
                    spacing: Style.space(2)

                    Column {
                      id: receivedColumn
                      width: parent.width
                      spacing: Style.space(2)
                      Repeater {
                        model: root.received
                        ReceivedRow {
                          required property var modelData
                          required property int index
                          width: receivedColumn.width
                          entry: modelData
                          place: index
                        }
                      }
                    }
                  }
                }
              }

              // ---- Away, not paired, or KDE Connect down ----
              // Away: when it was last seen, and Reconnect, in place (the
              // search runs here and the result lands here); its likely
              // causes behind Why?. Nothing paired: Add a device. KDE
              // Connect missing or down: the first run's card.
              Column {
                id: awayColumn
                visible: root.showMain && (!root.deviceHere || (root.callsHere && !root.screenHere))
                width: parent.width
                spacing: Style.space(8)
                readonly property bool away: !!root.device && root.device.paired === true && !!root.phone && root.phone.daemon

                Text {
                  textFormat: Text.PlainText
                  width: parent.width
                  wrapMode: Text.WordWrap
                  color: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  text: {
                    if (!root.phone || !root.snapshot) return "Looking for your devices…"
                    if (!root.phone.daemon) return "This computer is not ready for your devices yet."
                    if (!root.device) return "No device is paired yet."
                    if (root.callsHere) return "KDE Connect is away from " + Model.deviceLabel(root.device) + ". Its calls still reach this computer over Bluetooth."
                    return Model.deviceLabel(root.device) + " is away"
                  }
                }

                Repeater {
                  model: awayColumn.away ? root.awayInfo.lines.concat(root.awayWhy ? root.awayInfo.why : []) : []
                  Text {
                    required property string modelData
                    textFormat: Text.PlainText
                    width: awayColumn.width
                    wrapMode: Text.WordWrap
                    text: modelData
                    color: root.dim
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                }

                Row {
                  spacing: Style.space(8)
                  Button {
                    visible: awayColumn.away
                    text: root.awayInfo.searching ? "Looking…" : "Reconnect"
                    iconText: root.awayInfo.searching ? "\u{F0996}" : Model.GLYPH.refresh
                    iconSpinning: root.awayInfo.searching
                    enabled: !root.awayInfo.searching
                    tooltipText: "Looks for it on the network; connected devices stay connected"
                    bordered: true
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    onClicked: if (root.phone) root.phone.searchDevices(false)
                  }
                  Button {
                    visible: awayColumn.away && root.awayInfo.why.length > 0
                    text: root.awayWhy ? "Hide why" : "Why?"
                    tooltipText: "What likely keeps it away"
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    onClicked: root.awayWhy = !root.awayWhy
                  }
                  Button {
                    visible: awayColumn.away
                    text: "From anywhere"
                    iconText: Model.GLYPH.anywhere
                    tooltipText: "Reach it on any network, through a mesh such as Tailscale, or an address"
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    onClicked: if (root.device) root.openReach(String(root.device.id))
                  }
                  Button {
                    visible: !!root.snapshot && !awayColumn.away && !!root.phone
                    readonly property bool ready: !!root.phone && root.phone.daemon
                    text: ready ? "Add a device" : "Get this computer ready"
                    iconText: Model.GLYPH.chevronRight
                    bordered: true
                    foreground: root.foreground
                    fontFamily: root.fontFamily
                    fontSize: Style.font.bodySmall
                    onClicked: ready ? root.openAddDevice() : root.openReady()
                  }
                }

                // Before any device is set up: what the panel will show,
                // with a made-up phone (#62).
                Button {
                  visible: root.canPreview
                  text: "Preview with a demo phone"
                  iconText: Model.GLYPH.phone
                  tooltipText: "What the panel shows once a phone is set up; made-up data, nothing reaches a device"
                  bordered: true
                  foreground: root.foreground
                  fontFamily: root.fontFamily
                  fontSize: Style.font.bodySmall
                  onClicked: root.startPreview()
                }
              }

              // ---- Text messages, in place of everything above but the header;
              //      what they need (SMS, contacts), said above them ----
              SectionNote { note: root.showMessages ? root.sectionNotes.messages : null; width: parent.width }
              MessagesView {
                id: messagesView
                Binding { target: root.sms; property: "viewing"; value: root.opened && root.messagesOpen; when: !!root.sms }
                visible: root.showMessages
                width: parent.width
                // The page's own height, less what sits above it (the header,
                // a note) when the card cannot grow past the screen: the key
                // hints under the list stay in view.
                height: visible ? Math.max(Style.space(240), Math.min(Style.space(600),
                          panel.availableCardHeight - panel.verticalContentInset - pageHost.y - messagesView.y)) : 0
                sms: root.sms
                bar: root.bar
                hoverMovedTo: root.hoverMovedTo
                contactsAsk: root.sectionNotes.contacts && root.sectionNotes.contacts.kind === "ask" ? root.sectionNotes.contacts : null
                contactsWorking: !!root.phone && !!root.sectionNotes.contacts && root.phone.isBusy("feature:" + root.sectionNotes.contacts.key)
                onAllowContacts: { var n = root.sectionNotes.contacts; if (n && n.row) root.featureAction(n.row, root.device) }
                onThreadOpened: function(tid) { root.rememberThread(tid) }
                onReported: function(text) { if (root.phone) root.phone.report(text, false) }
                onUnreadToggled: root.toggleUnreadOnly()
                canCall: !!root.phone && !!root.device && (root.phone.callsReady(root.device.id) || (!!root.device.can && root.device.can.share === true))
                callTip: root.phone && root.device && root.phone.callsReady(root.device.id) ? "Call from here" : "Call from " + Model.deviceLabel(root.device) + "'s dialer"
                onCallRequested: function(number) { if (root.phone && root.device) root.phone.placeCall(String(root.device.id), number) }
                contacts: root.contacts
                cards: root.hasCards(root.device)
                settled: root.settled
                // Their card: a page pushed on the stack, so Back returns here.
                onContactRequested: function(id) { root.openContactsView(id) }
                // A text field here let go of the keyboard (Esc, a click
                // away): the panel's keys take it back, so the next Esc
                // still goes somewhere.
                onComposerFocusedChanged: {
                  if (composerFocused || !root.messagesOpen) return
                  Qt.callLater(function() { if (root.messagesOpen && !messagesView.composerFocused) keyCatcher.forceActiveFocus() })
                }
                foreground: root.foreground
                urgent: root.urgent
                fontFamily: root.fontFamily
              }

              // ---- Contacts, in place of everything above but the header;
              //      the ask for them is said here, above them ----
              SectionNote { note: root.showContacts ? root.sectionNotes.contacts : null; width: parent.width }
              ContactsView {
                id: contactsView
                visible: root.showContacts
                width: parent.width
                // The page's own height, less what sits above it (the header,
                // a note) when the card cannot grow past the screen: the key
                // hints under the list stay in view and the page never scrolls.
                height: visible ? Math.max(Style.space(240), Math.min(Style.space(600),
                          panel.availableCardHeight - panel.verticalContentInset - pageHost.y - contactsView.y)) : 0
                contacts: root.contacts
                device: root.device
                hoverMovedTo: root.hoverMovedTo
                noted: !!root.sectionNotes.contacts
                granted: root.contactsGranted
                bar: root.bar
                motion: root.motion
                onReported: function(text) { if (root.phone) root.phone.report(text, false) }
                onMessageContact: function(number, who) { root.messageContact(number, who, true) }
                sms: root.sms
                texts: root.hasTexts(root.device)
                settled: root.settled
                // Their conversation: a page pushed on the stack, so Back
                // returns here; none yet, a new message to them.
                onOpenConversation: function(tid, number, who, uid, typeHere) {
                  if (tid >= 0) root.openMessagesView(tid, false, true, uid)
                  else root.messageContact(number, who, typeHere)
                }
                onCallContact: function(number, who) { if (root.device) root.callBack({ device: String(root.device.id), number: number, who: who }) }
                onAppOpened: root.close()
                // The search let go of the keyboard (Esc, a click away): the
                // panel's keys take it back, so the next Esc still goes somewhere.
                onSearchFocusedChanged: {
                  if (searchFocused || !root.contactsOpen) return
                  Qt.callLater(function() { if (root.contactsOpen && !contactsView.searchFocused) keyCatcher.forceActiveFocus() })
                }
                foreground: root.foreground
                urgent: root.urgent
                fontFamily: root.fontFamily
              }

              // ---- All apps (#116), in place of everything above but the header ----
              AppsView {
                id: appsView
                visible: root.showAppsPage
                width: parent.width
                apps: root.allApps
                pinned: root.pinnedApps
                listState: root.appList ? root.appList.state : ""
                reading: !!root.phone && !!root.device && root.phone.appsReading(String(root.device.id))
                deviceName: root.device ? Model.deviceLabel(root.device) : ""
                isWorking: function(app) { return root.appWorking(app) }
                glide: root.cursorGlide
                cursorActive: root.cursorActive
                hoverTake: root.hoverTake
                motion: root.motion
                animate: root.settled
                foreground: root.foreground
                fontFamily: root.fontFamily
                onOpenRequested: function(app, pop) { root.openApp(app, pop) }
                onPinRequested: function(app, on) { root.pinApp(app, on) }
                onPinAtRequested: function(app, at) { root.pinAppAt(app, at) }
                onPinMoved: function(a, b) { root.movePinned(a, b) }
                onForgetRequested: function(app) { root.forgetApp(app) }
                onSoundRequested: function(app) { root.openSoundCard(app) }
                onRefreshRequested: if (root.device) root.readAppsFor(String(root.device.id), true)
                onHovered: root.cursorActive = true
                onSearchFocusedChanged: {
                  if (searchFocused || !root.appsOpen) return
                  Qt.callLater(function() { if (root.appsOpen && !appsView.searchFocused) keyCatcher.forceActiveFocus() })
                }
              }

              // ---- Settings, in place of everything above but the header ----
              SettingsView {
                id: settingsView
                visible: root.showSettings
                width: parent.width
                rows: root.showSettings ? root.settingsRows : []
                cursorIndex: root.cursorActive ? root.settingsIndex : -1
                cursorGlide: root.cursorGlide
                // The groups show what the page edits: a device's own
                // profile on its page, else the defaults.
                shortcutsShown: root.editedProfile.showShortcuts
                collapsed: root.collapsed
                flags: ({ showShortcuts: root.editedProfile.showShortcuts, showMedia: root.editedProfile.showMedia, showNotifications: root.editedProfile.showNotifications, showPhotos: root.editedProfile.showPhotos, showReceived: root.editedProfile.showReceived })
                order: root.editedProfile.shortcuts
                sectionOrder: root.editedProfile.sectionOrder
                barIndicators: root.editedProfile.barIndicators
                batteryLowOnly: root.editedProfile.batteryLowOnly
                scopeKind: root.screenId !== "" ? "screen" : root.reachId !== "" ? "reach" : root.editingDevice ? "device" : (["defaults", "connection", "addDevice", "ready"].indexOf(root.settingsScope) >= 0 ? root.settingsScope : "root")
                screenSetup: root.screenSetup
                screenQr: root.screenPairing ? root.screenPairing.qr : null
                screenOpen: root.screenId !== "" && !!root.phone && root.phone.screenIsOpen(root.screenId)
                onScreenPlaceChosen: function(docked) { if (root.screenDockedFor(root.screenId) !== docked) root.toggleScreenDocked(root.screenId) }
                onScreenCloseRequested: if (root.phone) root.phone.closeScreen(root.screenId)
                onAppSoundChosen: function(sound) { root.setAppSound(root.screenId, sound) }
                reachSetup: root.reachSetup
                onReachAddressSet: function(text) { root.reachAddressSet(text); keyCatcher.forceActiveFocus() }
                onReachFieldFocus: function(focused) {
                  root.reachFieldFocused = focused
                  if (!focused) Qt.callLater(function() { keyCatcher.forceActiveFocus() })
                }
                iconPicking: root.iconPicking
                unpairArmed: !!root.scopeDevice && root.unpairArmed === String(root.scopeDevice.id)
                deviceName: root.scopeDevice ? Model.deviceLabel(root.scopeDevice) : ""
                phone: root.phone
                panelBackground: root.bar ? root.bar.background : Color.background
                onRejectRequested: function(id) { root.cancelPairing(id) }
                pairingNotes: root.pairingNotes
                pairingSince: root.pairingSince
                pairClock: root.pairClock
                onDeviceMoveRequested: function(id, delta) { root.moveDevice(id, delta) }
                onNicknameSet: function(text) {
                  var t = String(text || "").replace(/\s+/g, " ").trim()
                  root.setIdentity({ nickname: t === "" ? null : t })
                  keyCatcher.forceActiveFocus()
                }
                onIconSet: function(code) { root.setIdentity({ icon: code === "" ? null : code }); root.iconPicking = false }
                onBarPlaceSet: function(place) { root.setIdentity({ bar: place }) }
                onNicknameFocus: function(focused) {
                  root.nicknameFocused = focused
                  if (!focused) Qt.callLater(function() { keyCatcher.forceActiveFocus() })
                }
                motion: root.motion
                animate: root.settled
                onFoldToggled: function(key) { root.toggleCollapsed(key) }
                setupFixing: root.phone ? root.phone.setupFixing : ({})
                network: root.phone ? root.phone.shownNetwork : ""
                appPlatform: root.appPlatform
                onAppPlatformSet: function(p) { root.setAppPlatform(p) }
                justPaired: root.justPaired
                onFixRequested: function(what) { root.fixRequested(what) }
                onFeatureRequested: function(i) { root.featureAction(root.settingsRows[i]) }
                onFeatureSwitched: function(i, on) { root.featureSwitch(root.settingsRows[i], on) }
                onFeatureOpened: function(i) { root.openScreenOptionsRow(i) }
                onFixAllRequested: root.fixAll()
                onFixWithAiRequested: function(what, index) { root.fixWithAi(what, index) }
                onCheckAgainRequested: if (root.phone && root.featureDevice()) root.phone.readFeatures(String(root.featureDevice().id), true)
                onReadyRequested: root.getReady()
                agentName: root.phone ? root.phone.agentName : ""
                fixAllCount: root.fixAllCount
                onIgnoreRequested: function(key, on) { root.ignoreCheck(key, on) }
                canPreview: root.canPreview
                onPreviewRequested: root.startPreview()
                foreground: root.foreground
                fontFamily: root.fontFamily
                onActivated: function(index) { root.activateSetting(index, true) }
                onMoveRequested: function(key, delta) { root.moveShortcutKey(key, delta) }
                onSectionMoveRequested: function(section, delta) { root.moveSectionKey(section, delta) }
                onBarMoveRequested: function(key, delta) { root.moveBarIndicator(key, delta) }
                onHovered: function(index) { root.hoverTake(function() { root.cursorActive = true; root.settingsIndex = index }) }
              }

            }
            // The old page held still while the demo turns live (backToSetup).
            Image {
              id: pageStill
              visible: false
              width: pageHost.width
              height: sourceSize.height / pageHost.dpr
              asynchronous: false
              cache: false
            }
          }
        }
      }
    }
  }

  // Editing: a section as one bar, its grip, its name and what it holds
  // now (or when it would show), and its switch. Dimmed while switched off.
  component EditBar: FoldBody {
    id: editBar
    property string section: ""
    property Item item: null
    readonly property int place: root.drawnSections.indexOf(section)
    readonly property string flag: root.sectionFlag(section)
    readonly property bool on: flag !== "" && root.profile[flag] === true
    readonly property string title: section === "actions" ? "SHORTCUTS" : section === "apps" ? "APPS" : (section === "media" ? "NOW PLAYING" : (section === "photos" ? "GALLERY" : (section === "received" ? "RECEIVED" : "NOTIFICATIONS")))
    readonly property string now: section === "actions" ? Model.shortcutsSummary(root.shownShortcutOrder)
      : section === "apps" ? (root.allApps.length > 0 ? Model.appsSummary(root.allApps, root.pinnedApps) : "")
      : section === "media" ? (root.shownPlayerObject ? Model.mediaSummary(root.shownPlayerObject.trackTitle, root.shownPlayerObject.trackArtist, "") : "")
      : section === "photos" ? (root.photos.length > 0 ? Model.photosSummary(root.photos) : "")
      : section === "received" ? (root.received.length > 0 ? Model.receivedSummary(root.received) : "")
      : (root.shownNotes.length > 0 ? Model.notificationsSummary(root.shownNotes) : "")
    open: root.editing
    motion: root.motion
    animate: root.settled

    CursorSurface {
      width: parent.width
      implicitHeight: barRow.implicitHeight + Style.space(12)
      hasCursor: false
      // Only while editing: hidden, it took the cursor from the section's own first tile.
      CursorStop { here: root.editing && root.cursorActive && root.focusSection === editBar.section; glide: root.cursorGlide }
      foreground: root.foreground
      // Solid while it moves, so what it passes over never shows through.
      color: sectionMove.from >= 0 && sectionMove.from === editBar.place ? Qt.tint(root.bar ? root.bar.background : Color.background, fill)
        : (hasCursor ? fill : "transparent")

      MouseArea {
        anchors.fill: parent
        hoverEnabled: true
        onEntered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = editBar.section })
        onClicked: root.toggleSectionShown(editBar.section)
      }

      RowLayout {
        id: barRow
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Style.space(8)
        anchors.rightMargin: Style.space(8)
        spacing: Style.space(10)

        ReorderGrip {
          order: sectionMove
          index: editBar.place
          item: editBar.item
          foreground: root.foreground
          fontFamily: root.fontFamily
        }
        ColumnLayout {
          Layout.fillWidth: true
          spacing: Style.space(1)
          opacity: editBar.on ? 1 : 0.5
          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: editBar.title
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
            elide: Text.ElideRight
          }
          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: !editBar.on ? "Hidden" : (editBar.now !== "" ? editBar.now.replace(/\s+/g, " ") : (Model.SECTION_EMPTY[editBar.section] || ""))
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }
        ToggleSwitch {
          Layout.alignment: Qt.AlignVCenter
          checked: editBar.on
          cursorRing: false
          foreground: root.foreground
          onToggled: root.toggleSectionShown(editBar.section)
        }
      }
    }
  }

  // Editing: a tile (a shortcut, a bar indicator). A chosen one (a − on its
  // corner) drags to another place and a click takes it away; the others
  // (dimmed, a +) are added with a click.
  component EditTile: BorderSurface {
    id: editTile
    property var tile: ({})
    // The order its chosen tiles move in (a Reorder), and what a click does.
    property var order: null
    signal toggle(string key)
    readonly property bool moving: !!order && order.from >= 0 && tile.chosen === true && order.from === tile.pos
    implicitHeight: editColumn.implicitHeight + Style.space(18)
    radius: Style.cornerRadius
    borderSpec: Border.controlSpec(tileMouse.containsMouse || moving ? "hover-cursor" : "normal", root.foreground, Color.accent)
    color: moving ? Qt.tint(root.bar ? root.bar.background : Color.background, Style.hoverFillFor(root.foreground, Color.accent))
      : (tileMouse.containsMouse ? Style.hoverFillFor(root.foreground, Color.accent) : "transparent")
    opacity: tile.chosen === true ? 1 : 0.45
    transform: ReorderShift { order: editTile.order; index: editTile.tile.chosen === true ? editTile.tile.pos : -1 }
    z: moving ? 10 : 0

    Column {
      id: editColumn
      anchors.centerIn: parent
      spacing: Style.space(4)
      Text {
        textFormat: Text.PlainText
        anchors.horizontalCenter: parent.horizontalCenter
        text: editTile.tile.glyph || ""
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading + 2
      }
      Text {
        textFormat: Text.PlainText
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, editTile.width - Style.space(8))
        elide: Text.ElideRight
        text: editTile.tile.label || ""
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }
    Text {
      textFormat: Text.PlainText
      anchors.top: parent.top
      anchors.right: parent.right
      anchors.margins: Style.space(3)
      text: editTile.tile.chosen === true ? Model.GLYPH.remove : Model.GLYPH.add
      color: editTile.tile.chosen === true ? root.foreground : Color.accent
      font.family: root.fontFamily
      font.pixelSize: Style.font.body
    }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: editTile.tile.chosen === true ? (pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor) : Qt.PointingHandCursor
      onClicked: editTile.toggle(editTile.tile.key)
    }
    DragHandler {
      target: null
      enabled: editTile.tile.chosen === true
      grabPermissions: PointerHandler.CanTakeOverFromAnything
      onActiveChanged: {
        if (active) editTile.order.begin(editTile.tile.pos, editTile.width)
        else if (editTile.order.from === editTile.tile.pos) editTile.order.release()
      }
      onTranslationChanged: if (active) editTile.order.dragBy(translation.x, translation.y)
    }
  }

  // Something needs the user (Model.settingsProblems): a dot on the gear,
  // until it is fixed (a check ignored on This computer no longer counts).
  component GearDot: Rectangle {
    anchors.right: parent.right
    anchors.top: parent.top
    anchors.margins: Style.space(3)
    width: Math.max(5, Math.round(Style.font.caption * 0.55))
    height: width
    radius: width / 2
    color: root.urgent
  }

  // Editing the bar: an indicator as the bar shows it, with a small caption.
  // A chosen one drags to another place (barMove) and a click takes it away;
  // the others (dimmed) are added with a click.
  component BarTile: Rectangle {
    id: barTile
    property var tile: ({})
    readonly property bool moving: barMove.from >= 0 && tile.chosen === true && barMove.from === tile.pos
    implicitHeight: tileColumn.implicitHeight + Style.space(6)
    radius: Style.cornerRadius
    color: moving ? Qt.tint(root.bar ? root.bar.background : Color.background, Style.hoverFillFor(root.foreground, Color.accent))
      : (barTileMouse.containsMouse ? Style.hoverFillFor(root.foreground, Color.accent) : "transparent")
    opacity: tile.chosen === true ? 1 : 0.4
    transform: ReorderShift { order: barMove; index: barTile.tile.chosen === true ? barTile.tile.pos : -1 }
    z: moving ? 10 : 0

    Column {
      id: tileColumn
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.top: parent.top
      anchors.topMargin: Style.space(3)
      spacing: Style.space(2)
      Item {
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.max(sampleText.implicitWidth, bubbleDot.width)
        height: sampleText.implicitHeight
        Text {
          id: sampleText
          textFormat: Text.PlainText
          anchors.centerIn: parent
          visible: barTile.tile.key !== "bubble"
          text: barTile.tile.sample || ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.body + 2
        }
        // The bubble is a count on the device glyph: drawn as the bar does.
        CountBubble {
          id: bubbleDot
          count: barTile.tile.key === "bubble" ? Number(barTile.tile.sample) || 0 : 0
          fontFamily: root.fontFamily
          anchors.centerIn: parent
          height: Math.round(sampleText.implicitHeight * 0.62)
        }
      }
      Text {
        anchors.horizontalCenter: parent.horizontalCenter
        width: Math.min(implicitWidth, barTile.width - Style.space(2))
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: barTile.tile.label || ""
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption - 1
      }
    }

    MouseArea {
      id: barTileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: barTile.tile.chosen === true ? (pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor) : Qt.PointingHandCursor
      onClicked: root.toggleBarOnPage(barTile.tile.key)
    }
    PanelToolTip {
      visible: barTileMouse.containsMouse && barMove.from < 0
      text: (barTile.tile.hint || "") + (barTile.tile.chosen === true ? " · click to take away, drag to move" : " · click to add")
    }
    DragHandler {
      target: null
      enabled: barTile.tile.chosen === true
      grabPermissions: PointerHandler.CanTakeOverFromAnything
      onActiveChanged: {
        if (active) barMove.begin(barTile.tile.pos, barTile.width)
        else if (barMove.from === barTile.tile.pos) barMove.release()
      }
      onTranslationChanged: if (active) barMove.dragBy(translation.x, translation.y)
    }
  }

  // The fading edge and arrow at an end of the albums row (the Flickable
  // `strip`); drawn over it, not in its content.
  component AlbumEdge: Rectangle {
    id: albumEdge
    required property var strip
    required property bool leading
    readonly property color panel: root.bar ? root.bar.background : Color.background
    parent: strip
    anchors.left: leading ? parent.left : undefined
    anchors.right: leading ? undefined : parent.right
    width: Style.space(40)
    height: parent.height
    opacity: leading ? (strip.atXBeginning ? 0 : 1) : (strip.atXEnd ? 0 : 1)
    visible: opacity > 0
    Behavior on opacity { NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }
    PanelActionButton {
      anchors.verticalCenter: parent.verticalCenter
      anchors.left: albumEdge.leading ? parent.left : undefined
      anchors.right: albumEdge.leading ? undefined : parent.right
      iconText: albumEdge.leading ? Model.GLYPH.left : Model.GLYPH.right
      tooltipText: albumEdge.leading ? "Earlier albums" : "More albums"
      size: Style.space(20)
      fontSize: Style.font.body
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: strip.glideAlbums(albumEdge.leading ? -1 : 1)
    }
    gradient: Gradient {
      orientation: Gradient.Horizontal
      GradientStop { position: 0; color: leading ? panel : Qt.rgba(panel.r, panel.g, panel.b, 0) }
      GradientStop { position: 1; color: leading ? Qt.rgba(panel.r, panel.g, panel.b, 0) : panel }
    }
  }

  // Files: one of the device's newest photos, square. A click opens it, the
  // corner button copies it, a drag drops the file into a window. In demo,
  // a part of the one demo picture (`clip`), so four look like four.
  component PhotoTile: CursorSurface {
    id: tile
    property var photo: ({})
    property int place: 0
    hasCursor: false
    CursorStop { here: root.cursorActive && root.focusSection === "photos" && root.photoIndex === place; glide: root.cursorGlide }
    foreground: root.foreground
    radius: Style.cornerRadius
    clip: true

    Item {
      anchors.fill: parent
      anchors.margins: Style.space(2)
      clip: true
      Image {
        readonly property var c: tile.photo.clip || [0, 0, 1, 1]
        width: parent.width / c[2]
        height: parent.height / c[3]
        x: -c[0] * width
        y: -c[1] * height
        source: tile.photo.thumb ? "file://" + encodeURI(tile.photo.thumb) : ""
        fillMode: Image.PreserveAspectCrop
        asynchronous: true
        smooth: true
        sourceSize.width: 512
      }
      // Without a thumbnail (or the demo picture): the kind of picture.
      Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        visible: !tile.photo.thumb
        text: tile.photo.video ? Model.GLYPH.video : Model.GLYPH.picture
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.heading
      }
    }
    // Opening: the file comes over first (a local copy), with a ring.
    readonly property bool opening: !!root.phone && root.phone.isBusy("open:" + String(photo.path || ""))
    Rectangle {
      anchors.centerIn: parent
      visible: tileOpenRing.visible
      opacity: tileOpenRing.opacity
      width: Style.font.heading * 1.6
      height: width
      radius: width / 2
      color: Qt.rgba(0, 0, 0, 0.55)
    }
    WaitRing {
      id: tileOpenRing
      anchors.centerIn: parent
      running: tile.opening
      motion: root.motion
      color: "white"
      size: Style.font.heading
    }
    // A video: a play mark in the corner, as galleries draw it.
    Rectangle {
      visible: tile.photo.video === true
      anchors.left: parent.left
      anchors.bottom: parent.bottom
      anchors.margins: Style.space(6)
      width: Style.font.heading
      height: width
      radius: width / 2
      color: Qt.rgba(0, 0, 0, 0.55)
      Text {
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: Model.GLYPH.play
        color: "white"
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
      }
    }
    // Hover without taking it from the buttons: ↗ shows only on this tile.
    HoverHandler { id: tileHover }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "photos"; root.photoIndex = tile.place })
      onClicked: root.openPhoto(tile.photo)
    }
    // Save and copy read the file over the network: each turns into the
    // ring while it works, and stays while it does, pointer on the tile or not.
    readonly property bool saving: !!root.phone && root.phone.isBusy("save:" + String(photo.path || ""))
    readonly property bool copying: !!root.phone && root.phone.isBusy("copy:" + String(photo.path || ""))
    WaitButton {
      id: saveTile
      anchors.top: parent.top
      anchors.right: copyTile.left
      visible: tileHover.hovered || tile.saving
      glyph: Model.GLYPH.download
      waiting: tile.saving
      motion: root.motion
      tooltipText: "Save a copy in Pictures"
      foreground: "white"
      fontFamily: root.fontFamily
      onClicked: if (root.phone && !tile.saving) root.phone.savePhoto(tile.photo.path)
    }
    WaitButton {
      id: copyTile
      anchors.top: parent.top
      anchors.right: parent.right
      visible: tileHover.hovered || tile.copying
      glyph: Model.GLYPH.clipboard
      waiting: tile.copying
      motion: root.motion
      tooltipText: tile.photo.video ? "Copy the file" : "Copy the image"
      foreground: "white"
      fontFamily: root.fontFamily
      onClicked: if (root.phone && !tile.copying) root.phone.copyFile(tile.photo.path)
    }
    PanelToolTip {
      visible: tileMouse.containsMouse
      text: (tile.photo.album || "Photo") + (tile.photo.video ? " · video" : "") + " · " + Model.threadTime(tile.photo.at, Date.now())
        + (tile.photo.video ? " · click to play" : " · click to open")
    }
  }

  // Received: a file the device sent. A click (or Enter) opens it in its
  // app, as Omarchy opens files (uwsm-app); the folder button shows it
  // selected in Files; × forgets it here (the file stays).
  component ReceivedRow: CursorSurface {
    id: rrow
    property var entry: ({})
    property int place: 0
    hasCursor: false
    CursorStop { here: root.cursorActive && root.focusSection === "received" && root.receivedIndex === place; glide: root.cursorGlide }
    foreground: root.foreground
    implicitHeight: rrowContent.implicitHeight + Style.space(10)

    MouseArea {
      id: rrowMouse
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "received"; root.receivedIndex = rrow.place })
      onClicked: root.openReceived(rrow.entry)
    }
    PanelToolTip {
      visible: rrowMouse.containsMouse
      text: "Open in its app"
    }
    RowLayout {
      id: rrowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(4)
      spacing: Style.space(10)
      Item {
        Layout.preferredWidth: Style.space(28)
        Layout.preferredHeight: Style.space(28)
        Image {
          anchors.fill: parent
          visible: status === Image.Ready
          // The bridge's safe copy (decoded in the sandbox), never the file.
          source: rrow.entry.preview ? "file://" + encodeURI(rrow.entry.preview) : ""
          fillMode: Image.PreserveAspectCrop
          asynchronous: true
          sourceSize.width: 64
        }
        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          visible: parent.children[0].status !== Image.Ready
          text: Model.isImage(rrow.entry.name) ? Model.GLYPH.picture : Model.GLYPH.document
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.heading
        }
      }
      ColumnLayout {
        Layout.fillWidth: true
        spacing: Style.space(1)
        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: rrow.entry.name || ""
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          elide: Text.ElideMiddle
        }
        Text {
          Layout.fillWidth: true
          textFormat: Text.PlainText
          text: Model.sizeText(rrow.entry.size) + " · " + Model.threadTime(rrow.entry.at, Date.now())
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
      PanelActionButton {
        iconText: Model.GLYPH.folderOpen
        tooltipText: "Show in Files"
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: root.showReceivedFolder(rrow.entry)
      }
      PanelActionButton {
        iconText: Model.GLYPH.close
        tooltipText: Model.keyTip("Forget it here, the file stays", "forget")
        foreground: root.foreground
        fontFamily: root.fontFamily
        onClicked: if (root.phone) root.phone.dismissReceived(rrow.entry)
      }
    }
  }

  component MediaCard: CursorSurface {
    id: card
    property var player: null
    property int cardIndex: 0
    // What the phone reports, and what the card shows. A seek makes the phone
    // report "paused" for a moment while it buffers; showing that flipped the
    // play/pause button and back. So a pause from the phone shows only once it
    // has lasted 1.5 s. A press here flips the button at once instead.
    readonly property bool reportedPlaying: !!(player && player.isPlaying)
    property bool playing: reportedPlaying

    onReportedPlayingChanged: {
      if (reportedPlaying) { playing = true; pauseGrace.stop() }
      else if (!playing) pauseGrace.stop()
      else pauseGrace.restart()
    }
    Timer {
      id: pauseGrace
      interval: 1500
      onTriggered: card.playing = card.reportedPlaying
    }

    function togglePlaying() {
      if (!player || !player.canTogglePlaying) return
      playing = !playing
      settle.restart()
      if (root.phone) root.phone.mediaAction("PlayPause", player)
    }
    // If the phone has not followed the press within 3 s, show what it reports.
    Timer {
      id: settle
      interval: 3000
      onTriggered: card.playing = card.reportedPlaying
    }

    // Artwork holds through a blank: if the phone re-sends track info the URL
    // can drop out for a moment, and the image would vanish and come back.
    // A real change of art (or a track with none) still lands, 2 s later.
    readonly property string reportedArt: player && player.trackArtUrl ? String(player.trackArtUrl) : ""
    property string artUrl: reportedArt
    onArtUrlChanged: if (root.phone) root.phone.requestArt(artUrl, player ? player.dbusName : "")
    onReportedArtChanged: {
      if (reportedArt !== "") { artUrl = reportedArt; artClear.stop() }
      else artClear.restart()
    }
    Timer {
      id: artClear
      interval: 2000
      onTriggered: card.artUrl = card.reportedArt
    }

    readonly property real length: player && player.lengthSupported ? player.length : 0
    readonly property real position: player && player.positionSupported ? player.position : 0
    readonly property bool seekable: !!(player && player.canSeek && player.positionSupported && length > 0)
    readonly property string app: player ? Model.playerApp(player.identity, root.device ? root.device.name : "") : ""
    readonly property string artist: player ? String(player.trackArtist || "").trim() : ""
    readonly property string title: player ? String(player.trackTitle || "").trim() : ""

    // The progress row rides out short pauses: a seek makes the phone report
    // "paused" while it buffers, and hiding the row on that made the card
    // collapse and come back. It goes only after a few seconds really paused.
    property bool showProgress: playing
    onPlayingChanged: {
      if (playing) { showProgress = true; progressGrace.stop() }
      else progressGrace.restart()
    }
    Timer {
      id: progressGrace
      interval: 4000
      onTriggered: card.showProgress = card.playing
    }

    hasCursor: false
    CursorStop { here: root.cursorActive && root.focusSection === "media"; glide: root.cursorGlide }
    foreground: root.foreground
    implicitHeight: cardContent.implicitHeight + Style.space(14)
    Component.onCompleted: {
      root.cardsBuilt += 1
      if (root.phone) root.phone.requestArt(artUrl, player ? player.dbusName : "")
    }

    // Drag the card sideways to page the carousel, as on the phone. Buttons
    // and the seek bar sit above this and keep their own presses.
    MouseArea {
      id: swipeArea
      anchors.fill: parent
      hoverEnabled: true
      preventStealing: true
      enabled: true
      property real startX: 0
      property real dx: 0
      cursorShape: root.players.length > 1 ? (pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor) : Qt.ArrowCursor
      onEntered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "media" })
      onPressed: function(mouse) { startX = mapToItem(null, mouse.x, 0).x; dx = 0 }
      onPositionChanged: function(mouse) {
        if (!pressed || root.players.length < 2) return
        dx = mapToItem(null, mouse.x, 0).x - startX
        if (Math.abs(dx) > 4) root.dragCarousel(dx)
      }
      onReleased: root.endCarouselDrag(root.players.length < 2 ? 0 : dx)
      onCanceled: root.endCarouselDrag(0)
    }

    ColumnLayout {
      id: cardContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(8)
      anchors.rightMargin: Style.space(8)
      spacing: Style.space(4)

      RowLayout {
        Layout.fillWidth: true
        spacing: Style.space(10)

        Item {
          Layout.preferredWidth: Style.space(44)
          Layout.preferredHeight: Style.space(44)

          Image {
            id: cardArt
            anchors.fill: parent
            // retainWhileLoading keeps the old picture up until the new one is
            // ready, so a reload never shows a gap.
            visible: source != "" && status !== Image.Error && status !== Image.Null
            // The phone's art, as a safe copy (decoded in the sandbox).
            source: root.phone ? root.phone.artFor(card.artUrl) : ""
            retainWhileLoading: true
            fillMode: Image.PreserveAspectCrop
            asynchronous: true
            sourceSize.width: 88
            sourceSize.height: 88
            opacity: card.playing ? 1.0 : 0.6
          }
          Text {
            textFormat: Text.PlainText
            anchors.centerIn: parent
            visible: !cardArt.visible
            text: Model.GLYPH.music
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.display
          }
        }

        ColumnLayout {
          Layout.fillWidth: true
          spacing: Style.space(2)

          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: card.title || card.app
            color: root.foreground
            opacity: card.playing ? 1.0 : 0.75
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideRight
          }
          Text {
            textFormat: Text.PlainText
            Layout.fillWidth: true
            text: card.artist && card.artist !== card.title ? card.app + " · " + card.artist : card.app
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            elide: Text.ElideRight
          }
        }

        Row {
          spacing: Style.space(2)
          Layout.alignment: Qt.AlignVCenter

          Repeater {
            model: 3
            WaitButton {
              required property int index
              // Play/pause flips at once (card.playing); a skip waits for the track.
              readonly property bool skipping: index !== 1 && !!root.phone && !!card.player
                && root.phone.isBusy(root.phone.skipKey(card.player, root.mediaKey(index)))
              waiting: skipping
              motion: root.motion
              glyph: index === 0 ? Model.GLYPH.previous
                : (index === 2 ? Model.GLYPH.next
                : (card.playing ? Model.GLYPH.pause : Model.GLYPH.play))
              fontSize: index === 1 ? Style.font.heading : Style.font.icon
              size: Style.space(28)
              foreground: root.foreground
              fontFamily: root.fontFamily
              enabled: !!card.player && !skipping && (index === 0 ? card.player.canGoPrevious
                : (index === 2 ? card.player.canGoNext : card.player.canTogglePlaying))
              // Enter plays/pauses, so the keyboard cursor sits on that button.
              hasCursor: index === 1 && root.cursorActive && root.focusSection === "media"
              onHovered: function(on) { if (on) root.hoverTake(function() { root.cursorActive = true; root.focusSection = "media" }) }
              onClicked: {
                if (index === 1) card.togglePlaying()
                else if (root.phone) root.phone.mediaAction(root.mediaKey(index), card.player)
              }
            }
          }
        }
      }

      // Progress: elapsed, a seek bar, total. Drag or click to jump.
      //
      // Only while playing: KDE Connect reports one position shared by all of
      // the phone's players (a paused YouTube "advanced" in step with a
      // playing podcast), so a paused card's position would be made up.
      RowLayout {
        Layout.fillWidth: true
        visible: card.length > 0 && card.showProgress
        spacing: Style.space(8)

        Text {
          textFormat: Text.PlainText
          Layout.preferredWidth: Style.space(38)
          text: Model.formatTime(seekBar.dragging ? seekBar.liveValue : card.position)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
        PanelSlider {
          id: seekBar
          Layout.fillWidth: true
          bar: root.bar
          minimum: 0
          maximum: Math.max(1, card.length)
          step: 1
          value: Math.min(card.position, card.length)
          enabled: card.seekable
          onReleased: function(v) { if (root.phone) root.phone.seek(card.player, v) }
        }
        Text {
          textFormat: Text.PlainText
          Layout.preferredWidth: Style.space(38)
          horizontalAlignment: Text.AlignRight
          text: Model.formatTime(card.length)
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }

  component ActionTile: CursorSurface {
    id: tile
    property var action: ({})
    property int tileIndex: 0
    readonly property bool working: root.phone ? root.phone.isBusy(action.key) : false
    // On (the Screen while its window is open): tinted in the accent, with
    // a ✕ to turn it off; a click brings it forward.
    readonly property bool isOn: root.actionOn(action.key)

    Rectangle {
      anchors.fill: parent
      radius: tile.radius
      color: Qt.rgba(Color.accent.r, Color.accent.g, Color.accent.b, 0.14)
      border.width: 1
      border.color: Color.accent
      opacity: tile.isOn ? 1 : 0
      visible: opacity > 0
      Behavior on opacity { NumberAnimation { duration: (tile.isOn ? Model.MOTION.inMs : Model.MOTION.outMs) * root.motion; easing.type: Easing.OutCubic } }
    }

    hasCursor: false
    CursorStop { here: root.cursorActive && root.focusSection === "actions" && root.actionIndex === tileIndex; glide: root.cursorGlide }
    foreground: root.foreground
    bordered: true
    opacity: action.enabled ? 1.0 : 0.4
    implicitHeight: tileColumn.implicitHeight + Style.space(18)

    Column {
      id: tileColumn
      anchors.centerIn: parent
      spacing: Style.space(4)

      Item {
        anchors.horizontalCenter: parent.horizontalCenter
        width: tileGlyph.implicitWidth
        height: tileGlyph.implicitHeight
        Text {
          id: tileGlyph
          textFormat: Text.PlainText
          anchors.centerIn: parent
          text: tile.action.glyph || ""
          color: tile.isOn ? Color.accent : root.foreground
          opacity: tile.working ? 0 : 1.0
          font.family: root.fontFamily
          font.pixelSize: Style.font.heading + 2
          Behavior on opacity { NumberAnimation { duration: Model.MOTION.outMs * root.motion; easing.type: Easing.OutCubic } }
        }
        WaitRing {
          anchors.centerIn: parent
          running: tile.working
          motion: root.motion
          color: root.foreground
          size: Math.round(Style.font.heading * 0.8)
        }
      }
      Text {
        textFormat: Text.PlainText
        anchors.horizontalCenter: parent.horizontalCenter
        text: tile.action.label || ""
        color: root.foreground
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
      }
    }

    MouseArea {
      id: tileMouse
      anchors.fill: parent
      hoverEnabled: true
      enabled: tile.action.enabled === true
      cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
      onEntered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "actions"; root.actionIndex = tile.tileIndex })
      onClicked: root.runAction(tile.action.key, true)
    }

    // What it needs has stopped: a dot, and a click asks to fix it.
    GearDot { visible: root.marks.shortcuts[tile.action.key] === true && !tile.isOn }

    // Turns it off (closes its screen's window), over the tile's own click.
    PanelActionButton {
      visible: tile.isOn
      anchors.top: parent.top
      anchors.right: parent.right
      anchors.margins: Style.space(2)
      size: Style.space(18)
      iconText: Model.GLYPH.close
      tooltipText: "Close its screen"
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: if (root.phone && root.device) root.phone.closeScreen(String(root.device.id))
    }
    // Where its sound plays (#129), at the other corner.
    PanelActionButton {
      visible: tile.isOn
      anchors.top: parent.top
      anchors.left: parent.left
      anchors.margins: Style.space(2)
      size: Style.space(18)
      iconText: ({ phone: Model.GLYPH.phone, both: Model.GLYPH.devices })[root.screenSoundNow] || Model.GLYPH.volume
      tooltipText: Model.keyTip("Its sound plays " + ({ phone: "on the device", both: "here and on the device" }[root.screenSoundNow] || "here") + " · change it", "sound")
      foreground: root.foreground
      fontFamily: root.fontFamily
      onClicked: root.openSoundCard(null)
    }

    PanelToolTip {
      visible: tileMouse.containsMouse && (tile.action.hint || "") !== ""
      text: tile.isOn ? "Its screen is open: click to bring it forward" : Model.keyTip(tile.action.hint || "", tile.action.key === "messages" ? "messages" : "")
      fontFamily: root.fontFamily
    }
  }

  // A problem as the card says it, in the page's card and in the card over
  // the panel: what stopped and where, then Fix (the plugin's steps; the
  // page its step is on), Details (Settings' status), Fix with AI, and how
  // many more wait. `card`: Model.problemCard's answer.
  component ProblemBody: Column {
    id: pb
    property var card: null
    property real titleRoom: 0
    property bool notNow: false
    readonly property var problem: card ? card.problem : null
    readonly property bool fixable: root.problemFixable(problem)
    readonly property bool working: !!root.phone && !!problem && root.phone.isBusy("problem:" + root.problemId(problem))
    signal fix()
    signal dismissed()
    spacing: Style.space(6)
    Text {
      width: parent.width - pb.titleRoom
      textFormat: Text.PlainText
      wrapMode: Text.WordWrap
      text: pb.problem ? pb.problem.label + (pb.problem.whereLabel ? " · " + pb.problem.whereLabel : "") : ""
      color: root.urgent
      font.family: root.fontFamily
      font.pixelSize: Style.font.bodySmall
      font.bold: true
    }
    Text {
      visible: text !== ""
      width: parent.width
      textFormat: Text.PlainText
      wrapMode: Text.WordWrap
      maximumLineCount: 4
      elide: Text.ElideRight
      text: pb.problem ? pb.problem.detail || "" : ""
      color: root.foreground
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
    Row {
      spacing: Style.space(6)
      Button {
        visible: pb.fixable
        text: pb.working ? "Working…" : "Fix"
        enabled: !pb.working
        tooltipText: "Does every step it can, then says what is left"
        bordered: true
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        onClicked: pb.fix()
      }
      Button {
        text: "Details"
        tooltipText: "Settings, where what stopped and its causes show"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        onClicked: { pb.dismissed(); root.openSettings() }
      }
      Button {
        text: "Fix with AI"
        tooltipText: root.phone && root.phone.agentName !== "" ? "Opens " + root.phone.agentName + ", your default coding agent, on what stopped" : "Choose your coding agent first (Omarchy's own choice), then again"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        onClicked: root.fixProblemWithAi(pb.problem)
      }
      Button {
        visible: !!pb.card && pb.card.more > 0
        text: "+" + (pb.card ? pb.card.more : 0) + " more"
        tooltipText: "Settings, where every one of them shows"
        foreground: root.dim
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        onClicked: { pb.dismissed(); root.openSettings() }
      }
      Button {
        visible: pb.notNow
        text: "Not now"
        tooltipText: "Leaves it, and does not do what you asked"
        foreground: root.foreground
        fontFamily: root.fontFamily
        fontSize: Style.font.caption
        onClicked: pb.dismissed()
      }
    }
  }

  // What a section says about its feature (Model.sectionNote), in place:
  // the one thing it needs, or that it stopped. A problem: one plain line
  // (the card at the top of the main page has its Fix, Details and Fix with
  // AI; the dot on the header says where it is). An ask: its one click here,
  // or waiting for the step on the device.
  component SectionNote: Rectangle {
    id: sn
    property var note: null
    readonly property bool problem: !!note && note.kind === "problem"
    readonly property bool acts: !!note && !!note.row && (note.row.steps || []).length > 0 && note.waiting !== true
    readonly property bool working: !!root.phone && !!note && root.phone.isBusy("feature:" + note.key)
    visible: !!note
    implicitHeight: visible ? noteColumn.implicitHeight + (problem ? Style.space(2) : Style.space(14)) : 0
    radius: Style.cornerRadius
    color: problem ? "transparent" : Qt.alpha(root.foreground, 0.06)
    border.width: problem ? 0 : 1
    border.color: Qt.alpha(root.foreground, 0.25)
    Column {
      id: noteColumn
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: sn.problem ? 0 : Style.space(8)
      anchors.rightMargin: sn.problem ? 0 : Style.space(8)
      spacing: Style.space(6)
      Text {
        width: parent.width
        textFormat: Text.PlainText
        wrapMode: Text.WordWrap
        text: sn.note ? sn.note.text : ""
        color: sn.problem ? root.dim : root.foreground
        font.family: root.fontFamily
        font.pixelSize: sn.problem ? Style.font.caption : Style.font.bodySmall
      }
      Row {
        visible: !sn.problem
        spacing: Style.space(6)
        Button {
          visible: sn.acts
          text: sn.working ? "Working…" : (sn.note && sn.note.fix ? "Allow" : "Set up")
          enabled: !sn.working
          tooltipText: "Allows it on " + Model.deviceLabel(root.device)
          bordered: true
          foreground: root.foreground
          fontFamily: root.fontFamily
          fontSize: Style.font.caption
          onClicked: root.featureAction(sn.note.row, root.device)
        }
        WaitRing {
          visible: !!sn.note && sn.note.waiting === true
          anchors.verticalCenter: parent.verticalCenter
          running: visible
          color: root.dim
          size: Math.round(Style.font.caption * 0.9)
        }
        Text {
          visible: !!sn.note && sn.note.waiting === true
          anchors.verticalCenter: parent.verticalCenter
          textFormat: Text.PlainText
          text: "Waiting for it…"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
        }
      }
    }
  }

  // One group of notifications (#435): its header and the newest one, and
  // open, the rest, which fold in and out as a section does. A group of one
  // is its notification alone.
  component NotificationGroup: Column {
    id: grp
    property var group: ({ key: "", notes: [], count: 0, dismissable: 0 })
    property int base: 0
    readonly property bool multi: group.count > 1
    readonly property bool open: multi && root.openGroups[group.key] === true
    readonly property real indent: multi ? Style.space(10) : 0
    spacing: Style.space(4)

    NotificationGroupHeader {
      visible: grp.multi
      width: grp.width
      group: grp.group
      rowIndex: grp.base
      open: grp.open
    }
    NotificationRow {
      x: grp.indent
      width: grp.width - grp.indent
      note: grp.group.notes[0]
      rowIndex: grp.base + (grp.multi ? 1 : 0)
    }
    FoldBody {
      width: grp.width
      open: grp.open
      motion: root.motion
      animate: root.settled
      spacing: Style.space(4)
      Repeater {
        model: grp.group.notes.slice(1)
        NotificationRow {
          required property var modelData
          required property int index
          x: grp.indent
          width: grp.width - grp.indent
          note: modelData
          rowIndex: grp.base + 2 + index
        }
      }
    }
  }

  // A group's header: how many and from which app, a click to open or fold
  // it, and the button that dismisses every one of them on the device.
  component NotificationGroupHeader: CursorSurface {
    id: gh
    property var group: ({ key: "", app: "", notes: [], count: 0, dismissable: 0 })
    property int rowIndex: 0
    property bool open: false
    readonly property bool dismissing: !!root.phone && group.notes.some(function(n) { return root.phone.isBusy("dismiss:" + n.id) })

    hasCursor: false
    CursorStop { here: root.cursorActive && root.focusSection === "notifications" && root.notifIndex === gh.rowIndex; glide: root.cursorGlide }
    foreground: root.foreground
    implicitHeight: Style.space(26)

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onEntered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "notifications"; root.notifIndex = gh.rowIndex })
      onClicked: root.toggleGroup(gh.group.key)
    }

    RowLayout {
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.verticalCenter: parent.verticalCenter
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(6)

      Text {
        textFormat: Text.PlainText
        Layout.alignment: Qt.AlignVCenter
        text: Model.GLYPH.chevronRight
        rotation: gh.open ? 90 : 0
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        Behavior on rotation { enabled: root.settled; NumberAnimation { duration: Model.MOTION.inMs * root.motion; easing.type: Easing.OutCubic } }
      }
      Text {
        textFormat: Text.PlainText
        Layout.fillWidth: true
        text: Model.groupTitle(gh.group)
        color: root.dim
        font.family: root.fontFamily
        font.pixelSize: Style.font.caption
        font.bold: true
        elide: Text.ElideRight
      }
      WaitButton {
        visible: gh.group.dismissable > 0
        glyph: Model.GLYPH.clearAll
        waiting: gh.dismissing
        motion: root.motion
        tooltipText: gh.dismissing ? "Dismissing on " + Model.deviceLabel(root.device) : Model.keyTip("Dismiss all " + gh.group.dismissable + " on " + Model.deviceLabel(root.device), "dismiss")
        foreground: root.foreground
        hoverColor: root.urgent
        fontFamily: root.fontFamily
        enabled: !!root.phone && !gh.dismissing
        onClicked: root.phone.dismissGroup(gh.group)
      }
    }
  }

  component NotificationRow: CursorSurface {
    id: row
    property var note: ({})
    property int rowIndex: 0
    readonly property bool replying: root.replyingTo !== "" && root.replyingTo === note.id
    readonly property string body: Model.notificationBody(note)
    readonly property bool expanded: root.expandedNotes[note.id] === true
    readonly property bool isText: root.isTextNotification(note)
    // Not a text: the app it came from, when it can open in a window here.
    readonly property var app: isText ? null : root.notificationApp(note)
    readonly property bool opensApp: !!app
    // A chat (WhatsApp, Signal...): its messages by sender, as plain text.
    readonly property var groups: Model.conversationGroups(note)
    readonly property bool isChat: groups.length > 0
    property bool chatTruncated: false
    readonly property var latest: Model.latestMessage(note)
    readonly property var titleParts: Model.chatTitle(note)
    readonly property string code: root.noteCode(note)
    readonly property bool canExpand: isChat ? (groups.length > 1 || chatTruncated || expanded
      || (!!latest && latest.text !== groups[groups.length - 1].text))
      : (bodyText.truncated || (expanded && bodyText.lineCount > 3))

    hasCursor: false
    CursorStop { here: root.cursorActive && root.focusSection === "notifications" && root.notifIndex === rowIndex; glide: root.cursorGlide }
    foreground: root.foreground
    implicitHeight: rowContent.implicitHeight + Style.space(14)

    onReplyingChanged: if (replying && root.replyTypeHere) Qt.callLater(function() { replyField.forceActiveFocus() })

    MouseArea {
      anchors.fill: parent
      hoverEnabled: true
      acceptedButtons: row.isText || row.opensApp ? Qt.LeftButton : Qt.NoButton
      cursorShape: row.isText || row.opensApp ? Qt.PointingHandCursor : Qt.ArrowCursor
      onEntered: root.hoverTake(function() { root.cursorActive = true; root.focusSection = "notifications"; root.notifIndex = row.rowIndex })
      onClicked: {
        if (row.isText) root.openNotificationConversation(row.note)
        else if (row.opensApp) root.openApp(row.app)
      }
    }

    RowLayout {
      id: rowContent
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.top: parent.top
      anchors.topMargin: Style.space(7)
      anchors.leftMargin: Style.space(10)
      anchors.rightMargin: Style.space(6)
      spacing: Style.space(10)

      Item {
        Layout.alignment: Qt.AlignTop
        Layout.topMargin: Style.space(2)
        Layout.preferredWidth: Style.space(22)
        Layout.preferredHeight: Style.space(22)

        Image {
          id: appIcon
          anchors.fill: parent
          visible: status === Image.Ready
          source: row.note.icon ? "file://" + row.note.icon : ""
          fillMode: Image.PreserveAspectFit
          asynchronous: true
          sourceSize.width: 44
          sourceSize.height: 44
        }
        Text {
          textFormat: Text.PlainText
          anchors.centerIn: parent
          visible: !appIcon.visible
          text: Model.GLYPH.bell
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.icon
        }
      }

      ColumnLayout {
        Layout.fillWidth: true
        Layout.alignment: Qt.AlignTop
        spacing: Style.space(2)

        Text {
          textFormat: Text.PlainText
          Layout.fillWidth: true
          visible: text !== ""
          text: String(row.note.app || "").toUpperCase()
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
          font.letterSpacing: 1.0
          elide: Text.ElideRight
        }
        // The title; a group chat's unread count sits beside it, dimmed,
        // and stays in view while a long name shortens. The title may use
        // the whole row but the count's room, so it is cut only when it does
        // not fit; the count follows the text as drawn (contentWidth), since
        // a measured width can fall short of a drawn emoji.
        Item {
          Layout.fillWidth: true
          implicitHeight: noteTitle.implicitHeight
          Text {
            id: noteTitle
            width: parent.width - (chatCount.visible ? chatCount.implicitWidth + Style.space(6) : 0)
            textFormat: Text.PlainText
            text: row.titleParts.title
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.body
            font.bold: true
            elide: Text.ElideRight
          }
          Text {
            id: chatCount
            visible: text !== ""
            x: Math.min(noteTitle.contentWidth, noteTitle.width) + Style.space(6)
            y: noteTitle.baselineOffset - baselineOffset
            textFormat: Text.PlainText
            text: row.titleParts.count
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
          }
        }
        // Three lines, and the whole message on a click (or e).
        Text {
          id: bodyText
          textFormat: Text.PlainText
          Layout.fillWidth: true
          visible: row.body !== "" && !row.isChat
          text: row.body
          color: root.foreground
          opacity: 0.8
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          wrapMode: Text.Wrap
          maximumLineCount: row.expanded ? 500 : 3
          elide: Text.ElideRight

          MouseArea {
            anchors.fill: parent
            enabled: bodyText.truncated || (row.expanded && bodyText.lineCount > 3)
            cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
            onClicked: root.toggleExpanded(row.note)
          }
        }
        // A chat: like the phone, folded it is the latest message and who
        // sent it; all of it on a click (or e). Names are bold by font, never by markup: nothing the phone
        // sends is interpreted.
        ColumnLayout {
          Layout.fillWidth: true
          visible: row.isChat
          spacing: Style.space(4)
          Repeater {
            model: row.expanded ? row.groups : (row.latest ? [row.latest] : [])
            ColumnLayout {
              id: chatGroup
              required property var modelData
              required property int index
              Layout.fillWidth: true
              spacing: 0
              Text {
                Layout.fillWidth: true
                visible: text !== ""
                textFormat: Text.PlainText
                text: chatGroup.modelData.sender
                color: root.foreground
                opacity: 0.9
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                elide: Text.ElideRight
              }
              Text {
                Layout.fillWidth: true
                textFormat: Text.PlainText
                text: chatGroup.modelData.text
                color: root.foreground
                opacity: 0.8
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                wrapMode: Text.Wrap
                maximumLineCount: row.expanded ? 500 : 3
                elide: Text.ElideRight
                onTruncatedChanged: if (!row.expanded) row.chatTruncated = truncated
                Component.onCompleted: if (!row.expanded) row.chatTruncated = truncated

                MouseArea {
                  anchors.fill: parent
                  enabled: row.canExpand
                  cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                  onClicked: root.toggleExpanded(row.note)
                }
              }
            }
          }
        }
        Text {
          // Only when there is more to show or hide.
          visible: row.canExpand
          textFormat: Text.PlainText
          text: row.expanded ? "Show less" : "Show all"
          color: root.dim
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          font.underline: moreMouse.containsMouse
          MouseArea {
            id: moreMouse
            anchors.fill: parent
            hoverEnabled: true
            cursorShape: Qt.PointingHandCursor
            onClicked: root.toggleExpanded(row.note)
          }
        }

        Flow {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(4)
          visible: (row.code !== "" || (row.note.actions || []).length > 0) && !row.replying
          spacing: Style.space(6)

          // Copy code leads, as the phone draws it; the code as the label.
          Button {
            visible: row.code !== ""
            text: "Copy " + row.code
            tooltipText: Model.keyTip("Copy the code", "copyCode")
            foreground: root.foreground
            fontFamily: root.fontFamily
            fontSize: Style.font.caption
            bordered: true
            verticalPadding: Style.space(2)
            horizontalPadding: Style.space(8)
            onClicked: root.copyCode(row.note)
          }
          Repeater {
            model: row.note.actions || []
            Item {
              id: noteAction
              required property var modelData
              readonly property bool working: !!root.phone && root.phone.isBusy("action:" + row.note.id + ":" + String(modelData))
              implicitWidth: noteActionButton.implicitWidth
              implicitHeight: noteActionButton.implicitHeight
              Button {
                id: noteActionButton
                anchors.fill: parent
                text: String(noteAction.modelData)
                foreground: root.foreground
                fontFamily: root.fontFamily
                fontSize: Style.font.caption
                bordered: true
                verticalPadding: Style.space(2)
                horizontalPadding: Style.space(8)
                opacity: noteAction.working ? 0 : 1.0
                enabled: !noteAction.working
                Behavior on opacity { NumberAnimation { duration: Model.MOTION.outMs * root.motion; easing.type: Easing.OutCubic } }
                onClicked: {
                  root.phone.notificationAction(row.note, String(noteAction.modelData))
                  root.markNotificationSeen(row.note)
                }
              }
              WaitRing {
                anchors.centerIn: parent
                running: noteAction.working
                motion: root.motion
                color: root.foreground
                size: Math.round(Style.font.bodySmall * 0.8)
              }
            }
          }
        }

        RowLayout {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(4)
          visible: row.replying
          spacing: Style.space(6)

          PanelField {
            id: replyField
            Layout.fillWidth: true
            placeholderText: "Reply to " + Model.notificationTitle(row.note)
            foreground: root.foreground
            font.family: root.fontFamily
            onActiveFocusChanged: root.replyFocused = activeFocus
            // Esc closes the reply; what was written stays (it threw it away).
            onSteppedOut: root.closeReply()
            onAccepted: {
              if (text.trim() === "") return
              root.phone.reply(row.note, text)
              root.markNotificationSeen(row.note)
              text = ""
              root.closeReply()
            }
            // Enter is taken here: TextInput passes it on after onAccepted,
            // and the key catcher would open this reply again.
            Keys.onPressed: function(event) {
              if (event.key !== Qt.Key_Return && event.key !== Qt.Key_Enter) return
              event.accepted = true
              accepted()
            }
          }
          PanelActionButton {
            iconText: Model.GLYPH.send
            tooltipText: "Send reply"
            foreground: root.foreground
            fontFamily: root.fontFamily
            enabled: replyField.text.trim() !== ""
            onClicked: replyField.accepted()
          }
        }
      }

      Row {
        Layout.alignment: Qt.AlignTop
        spacing: Style.space(2)

        PanelActionButton {
          visible: row.isText
          iconText: Model.GLYPH.messages
          tooltipText: Model.keyTip("Open the conversation", "open")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.openNotificationConversation(row.note)
        }
        // Its app in a window here (the app, not this notification's own
        // screen: KDE Connect cannot open that, #122).
        WaitButton {
          visible: row.opensApp
          glyph: Model.GLYPH.window
          waiting: root.appWorking(row.app)
          motion: root.motion
          tooltipText: Model.keyTip("Open " + (row.app ? row.app.name : "") + " in a window", "open")
          foreground: root.foreground
          fontFamily: root.fontFamily
          onClicked: root.openApp(row.app)
        }
        // While a sent reply is on its way, its button is the ring.
        WaitButton {
          readonly property bool sending: !!root.phone && root.phone.isBusy("reply:" + row.note.id)
          visible: !!row.note.replyId
          glyph: Model.GLYPH.reply
          waiting: sending
          motion: root.motion
          tooltipText: sending ? "Sending the reply" : Model.keyTip("Reply", "reply")
          foreground: root.foreground
          fontFamily: root.fontFamily
          enabled: !sending
          onClicked: row.replying ? root.closeReply() : root.openReply(row.note, true)
        }
        // The X turns into the ring until the phone has let it go.
        WaitButton {
          readonly property bool dismissing: !!root.phone && root.phone.isBusy("dismiss:" + row.note.id)
          visible: row.note.dismissable === true
          glyph: Model.GLYPH.close
          waiting: dismissing
          motion: root.motion
          tooltipText: dismissing ? "Dismissing on " + Model.deviceLabel(root.device) : Model.keyTip("Dismiss on " + Model.deviceLabel(root.device), "dismiss")
          foreground: root.foreground
          hoverColor: root.urgent
          fontFamily: root.fontFamily
          enabled: !!root.phone && !dismissing
          onClicked: root.phone.dismiss(row.note)
        }
      }
    }
  }
}
