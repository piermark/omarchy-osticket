import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// osTicket's staff panel from the bar: the open tickets are counted in the bar,
// and the panel logs in, lists, searches, shows, answers and closes tickets. The
// helper does all the talking to the server; see the notes at its top.
BarWidget {
  id: root
  moduleName: "community.osticket"

  // open/close/opened is what `omarchy-shell shell toggle <id>` looks for.
  property bool opened: false
  property string view: "list" // setup, login, code, list, ticket, form
  property bool busy: false
  property string message: ""
  property bool messageIsError: false

  // Shared by the widgets of all screens, written by the helper.
  property var shared: ({})
  property bool resumed: false
  property bool remember: false
  property bool savedLogin: false
  readonly property bool loggedIn: shared.loggedIn === true
  readonly property var queues: shared.queues || []
  readonly property string counterQueue: {
    var wanted = String(shared.counter || "").toLowerCase()
    var found = queues.filter(function(q) { return q.id === wanted || q.name.toLowerCase() === wanted })[0] || queues[0]
    return found ? found.id : ""
  }
  readonly property string counter: loggedIn && counterQueue ? countOf(counterQueue) : ""

  property var list: ({ tickets: [] })
  property string queue: ""
  property string query: ""
  property int page: 1
  property int selected: 0

  property var ticket: null
  property var images: ({})
  property bool noting: false
  // What is being written, kept per ticket until it is sent.
  property var drafts: ({})
  // An action waiting for a yes: { cmd, status, question }
  property var pending: null
  property bool showDetails: false

  property bool showStatuses: false
  property bool showActions: false

  // Files to send with the text, per ticket like the drafts: { path, name } or
  // { id, name } for one that came with a ready-made answer.
  property var attachments: ({})
  readonly property string draftKey: view === "form" ? "new" : ticket ? ticket.id : ""
  readonly property var attached: attachments[draftKey] || []
  property bool picking: false

  // A form of osTicket's: { kind: "action", "new" or "person", fields, extra… }
  property var form: null
  property var formValues: ({})
  property var person: ({ id: "", email: "", name: "" })
  property var people: []

  // The queue on show and those above it, as names: a row of tabs for each level.
  readonly property var trail: {
    var current = query.trim() ? null : queues.filter(function(q) { return q.id === root.queue })[0]
    return current ? current.name.split(" › ") : []
  }
  function level(depth) {
    if (depth > trail.length) return []
    var above = trail.slice(0, depth).join(" › ")
    return queues.filter(function(q) {
      var path = q.name.split(" › ")
      return path.length === depth + 1 && path.slice(0, depth).join(" › ") === above
    })
  }

  readonly property string scriptPath: String(Qt.resolvedUrl("osticket")).replace(/^file:\/\//, "")

  function open() { opened = true }
  function close() { opened = false }
  function toggle() { opened = !opened }

  function countOf(id) {
    var n = (shared.counts || {})[id]
    return n === undefined ? "" : /^\d+$/.test(n) ? Commons.I18n.formatNumber(Number(n)) : String(n)
  }

  onOpenedChanged: {
    if (!opened) return
    if (view === "list") loadList()
    else focusView()
  }

  function focusView() {
    Qt.callLater(function() {
      if (root.opened && panel.focusTarget) panel.focusTarget.forceActiveFocus()
    })
  }

  function say(text, isError) {
    message = text
    messageIsError = isError === true
  }

  // --- helper ---------------------------------------------------------------

  component Helper: Process {
    id: helper
    property var done: null
    property string payload: ""
    command: ["python3", "-I", root.scriptPath]
    stdinEnabled: true
    property bool stopped: false
    // Watchdog: a helper that never exits is stopped, so later requests are not stuck behind it.
    property Timer watchdog: Timer {
      interval: 480000
      onTriggered: if (helper.running) { helper.stopped = true; helper.running = false }
    }
    // Over stdin: a password in the arguments would be readable by others.
    function send(order, callback) {
      if (running) return false
      payload = JSON.stringify(order) + "\n"
      done = callback
      stopped = false
      stdinEnabled = true
      watchdog.restart()
      running = true
      return true
    }
    onStarted: { write(payload); payload = ""; stdinEnabled = false }
    // The callback may start the next request, so it waits for the output and
    // the end of the process, whichever comes last.
    property string raw: ""
    property bool complete: false
    function finish() {
      grace.stop()
      var callback = done, reply
      watchdog.stop()
      try { reply = JSON.parse(raw) } catch (e) { reply = { ok: false, error: "page", detail: "invalid helper response" } }
      if (stopped) reply = { ok: false, error: "stopped" }
      done = null
      raw = ""
      complete = false
      if (callback) callback(reply)
    }
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: { helper.raw = text; helper.complete = true; if (!helper.running) helper.finish() }
    }
    onRunningChanged: if (!running) { if (complete) finish(); else grace.restart() }
    property Timer grace: Timer { interval: 1000; onTriggered: if (!helper.running && helper.done) helper.finish() }
  }

  Helper { id: main }
  Helper { id: poller }
  Helper { id: loader }

  // One request at a time; what is asked meanwhile waits its turn.
  property var waiting: null
  function ask(order, onOk) {
    busy = true
    pending = null
    var started = main.send(order, function(reply) {
      var next = root.waiting
      root.waiting = null
      if (next) { root.busy = false; root.ask(next.order, next.onOk); if (order.cmd === "list") return }
      else root.busy = false
      if (reply.ok) { onOk(reply); return }
      if (reply.error === "config") { root.view = "setup"; root.say(""); root.focusView(); return }
      if (reply.error === "login" || reply.error === "code") {
        root.keepDraft()
        if (reply.server && !addressField.text) addressField.text = reply.server
        root.view = reply.error
        if (reply.user && !userField.text) userField.text = reply.user
        root.say(reply.error === "login" && order.cmd !== "list" && order.cmd !== "login" ? strings.t("error.login") : "", true)
        root.focusView()
        return
      }
      root.say(root.errorText(reply, order.cmd), true)
    })
    if (!started) waiting = { order: order, onOk: onOk }
  }

  function errorText(reply, cmd) {
    var known = ["config", "network", "timeout", "busy", "stopped", "refused", "locked", "uncertain", "address", "file", "clipboard", "date"].indexOf(reply.error) >= 0 ? reply.error : "page"
    if (known === "refused" && (cmd === "login" || cmd === "code")) known = "refused." + cmd
    return strings.t("error." + known).replace("%1", function() { return reply.detail || "" }).trim()
  }

  // --- actions --------------------------------------------------------------

  function setUp() {
    if (busy || !addressField.text.trim()) return
    say("")
    ask({ cmd: "setup", url: addressField.text.trim() }, function(reply) {
      addressField.text = reply.url
      root.view = "login"
      root.say("")
      root.focusView()
    })
  }

  function logIn() {
    if (busy || !userField.text || !passwordField.text) return
    var password = passwordField.text
    passwordField.text = ""
    say("")
    ask({ cmd: "login", user: userField.text.trim(), password: password, remember: root.remember }, function(reply) {
      root.savedLogin = reply.saved === "keyring" || reply.saved === "file"
      root.entered(reply.code)
      if (reply.saved === "file") root.say(strings.t("remember.file"), false)
    })
  }

  function sendCode() {
    if (busy || !codeField.text.trim()) return
    var code = codeField.text.trim()
    codeField.text = ""
    say("")
    ask({ cmd: "code", code: code }, function() { root.entered(false) })
  }

  function entered(needsCode) {
    say("")
    view = needsCode ? "code" : form && form.kind === "new" ? "form" : ticket ? "ticket" : "list"
    if (view !== "code") loadList()
    if (view === "ticket") loadTicket(ticket.id)
    focusView()
  }

  function forgetSaved() {
    ask({ cmd: "forget" }, function() {
      root.savedLogin = false
      root.remember = false
      root.logOut()
    })
  }

  function logOut() {
    ask({ cmd: "logout" }, function() {
      root.ticket = null
      root.list = { tickets: [] }
      root.images = ({})
      root.drafts = ({})
      root.attachments = ({})
      root.form = null
      root.queue = ""
      root.page = 1
      searchField.text = ""
      root.view = "login"
      root.say("")
      root.focusView()
    })
  }

  function loadList() {
    debounce.stop()
    ask({ cmd: "list", queue: queue, query: query.trim(), page: page }, function(reply) {
      if (reply.queue) root.queue = reply.queue
      root.list = reply
      root.selected = 0
      listFlick.contentY = 0
      if (root.view === "list") root.say(reply.notice || "", true)
      root.refreshCounts()
    })
  }

  function pick(id) {
    queue = id
    page = 1
    searchField.text = ""
    debounce.stop()
    loadList()
  }

  function loadTicket(id, note) {
    ask({ cmd: "ticket", id: id }, function(reply) {
      var fresh = !root.ticket || root.ticket.id !== reply.id
      root.keepDraft()
      if (fresh) { root.images = ({}); root.noting = !reply.canReply }
      root.ticket = reply
      root.view = "ticket"
      root.showStatuses = false
      root.showActions = false
      root.form = null
      root.say(note || reply.notice || "", !note)
      editor.text = root.drafts[reply.id] || ""
      threadFlick.settle = true
      threadFlick.toEnd()
      root.loadImages()
      root.focusView()
    })
  }

  function keepDraft() {
    if (ticket) drafts[ticket.id] = editor.text
  }

  function back() {
    keepDraft()
    ticket = null
    pending = null
    view = "list"
    loadList()
    focusView()
  }

  // The newest pictures of the ticket on show, one after the other.
  function loadImages() {
    if (!ticket || loader.running) return
    var found = 0
    for (var i = ticket.entries.length - 1; i >= 0; i--) {
      var files = ticket.entries[i].files
      for (var j = 0; j < files.length; j++) {
        if (!files[j].image || ++found > 15) continue
        var url = files[j].url
        if (images[url] !== undefined) continue
        loader.send({ cmd: "file", url: url, image: true }, function(reply) {
          var next = Object.assign({}, root.images)
          next[url] = reply.ok ? reply.path : ""
          root.images = next
          root.loadImages()
        })
        return
      }
    }
  }

  function download(file) {
    if (busy) return
    ask({ cmd: "file", url: file.url, name: file.name }, function(reply) {
      root.say(strings.t("saved").replace("%1", function() { return reply.path }))
    })
  }

  function lookAt(file) {
    if (busy) return
    if (images[file.url]) { openPath(images[file.url]); close(); return }
    ask({ cmd: "file", url: file.url, name: file.name, look: true }, function(reply) {
      if (reply.open) { root.say(""); root.openPath(reply.path); root.close() }
      else root.say(strings.t("saved").replace("%1", function() { return reply.path }))
    })
  }

  function openPath(path) {
    if (!path) return
    // Documents go to LibreOffice whatever the desktop's default is: that can be
    // an online assistant, and what is in a ticket should not leave with a click.
    var office = path[0] === "/" && /\.(docx?|xlsx?|pptx?|od[tsp]|rtf|csv)$/i.test(path)
    Quickshell.execDetached(office ? ["libreoffice", "--view", path] : ["xdg-open", path])
  }

  function submit() {
    if (busy || !ticket || !editor.text.trim()) return
    if (noting) { act({ cmd: "note" }); return }
    var to = [ticket.recipient].concat(ticket.copies).filter(function(a) { return a }).join(", ")
    pending = { cmd: "reply", question: strings.t("confirm.reply").replace("%1", function() { return to }) }
  }

  // --- files and ready-made answers

  function setAttached(key, files) {
    var next = Object.assign({}, attachments)
    next[key] = files
    attachments = next
  }
  function addFiles(files) { setAttached(draftKey, attached.concat(files).slice(0, 20)) }
  function dropFile(index) { setAttached(draftKey, attached.filter(function(f, i) { return i !== index })) }

  function pickFiles() {
    if (picker.running) return
    picking = true
    picker.running = true
  }

  Process {
    id: picker
    command: ["omarchy-file-select", "--multiple", "--title", strings.t("attach")]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var files = text.split("\n").filter(function(path) { return path[0] === "/" })
          .map(function(path) { return { path: path, name: path.split("/").pop() } })
        if (files.length) root.addFiles(files)
      }
    }
    onRunningChanged: if (!running) root.picking = false
  }

  function pasteImage() {
    ask({ cmd: "paste" }, function(reply) {
      root.say("")
      root.addFiles([{ path: reply.path, name: reply.path.split("/").pop() }])
    })
  }

  function insertCanned(choice) {
    if (!ticket || !choice) return
    ask({ cmd: "canned", id: ticket.id, canned: choice }, function(reply) {
      editor.insert(editor.cursorPosition, reply.text)
      if (reply.files.length) root.addFiles(reply.files)
      editor.forceActiveFocus()
    })
  }

  // --- osTicket's forms

  function showForm(next) {
    var values = {}
    var all = next.fields.concat(next.extra || [])
    for (var i = 0; i < all.length; i++) {
      var f = all[i]
      // Another topic brings other fields; what is filled in already stays.
      values[f.name] = next.kind === "new" && form && form.kind === "new" && formValues[f.name] !== undefined && f.name !== "topicId"
        ? formValues[f.name] : f.value
    }
    if (!form || form.kind !== next.kind) { person = { id: "", email: "", name: "" }; people = []; personField.text = "" }
    formValues = values
    form = next
    view = "form"
    say("")
    formFlick.contentY = 0
    focusView()
  }

  function setValue(name, value) {
    var next = Object.assign({}, formValues)
    next[name] = value
    formValues = next
  }

  function openAction(action) {
    if (busy || !ticket) return
    if (action === "change-user" || action === "add-cc") {
      showForm({ kind: "person", action: action, title: strings.t("action." + action), text: "", fields: [] })
      return
    }
    ask({ cmd: "form", id: ticket.id, action: action }, function(reply) {
      reply.kind = "action"
      root.showForm(reply)
    })
  }

  function openNew(topic) {
    ask({ cmd: "new", topic: topic }, function(reply) {
      root.showForm({ kind: "new", title: strings.t("new"), text: "", fields: reply.fields, extra: reply.extra, canAttach: reply.canAttach, topic: topic })
    })
  }

  function findPeople() {
    var wanted = personField.text.trim()
    if (wanted.length < 3) { people = []; return }
    ask({ cmd: "users", query: wanted }, function(reply) { root.people = reply.users; root.say("") })
  }

  // Here and not in the row: choosing empties the list, the row with it.
  function choosePerson(user) {
    personField.text = user.name + " <" + user.email + ">"
    person = user
  }

  function sendForm() {
    if (busy || !form) return
    say("")
    if (form.kind === "new") {
      var typed = personField.text.trim()
      var email = person.email || (typed.indexOf("@") > 0 ? typed : "")
      if (!email) { say(strings.t("need.user"), true); return }
      if (!form.topic) { say(strings.t("need.topic"), true); return }
      ask({ cmd: "create", topic: form.topic, email: email, name: person.name, values: formValues, files: attached }, function(reply) {
        root.setAttached("new", [])
        root.form = null
        root.person = { id: "", email: "", name: "" }
        personField.text = ""
        if (reply.id) root.loadTicket(reply.id, strings.t("created"))
        else { root.view = "list"; root.loadList() }
      })
      return
    }
    var id = ticket.id, action = form.action
    if (form.kind === "person") {
      if (!person.id) { say(strings.t("need.user"), true); return }
      ask({ cmd: action === "change-user" ? "owner" : "addcc", id: id, user: person.id }, function() { root.loadTicket(id, strings.t("done.action")) })
      return
    }
    ask({ cmd: "submit", id: id, action: action, values: formValues }, function() {
      if (action === "status/delete") { root.form = null; root.back() }
      else root.loadTicket(id, strings.t("done.action"))
    })
  }

  function leaveForm() {
    var kind = form ? form.kind : ""
    form = null
    say("")
    view = kind === "new" || !ticket ? "list" : "ticket"
    if (kind === "new") loadList()
    focusView()
  }

  function act(action) {
    if (busy || !ticket) return
    var id = ticket.id, writes = action.cmd === "reply" || action.cmd === "note"
    var sent = writes ? editor.text : ""
    say("")
    ask({ cmd: action.cmd, id: id, status: action.status || "", text: sent, files: writes ? attached : [] }, function() {
      if (writes) {
        root.setAttached(id, [])
        if (root.ticket && root.ticket.id === id && editor.text === sent) editor.text = ""
        root.drafts[id] = root.ticket && root.ticket.id === id ? editor.text : ""
      }
      if (root.ticket && root.ticket.id === id) root.loadTicket(id, strings.t("done." + action.cmd))
    })
  }

  function move(step) {
    var n = list.tickets.length
    if (!n) return
    selected = Math.max(0, Math.min(n - 1, selected + step))
    Qt.callLater(function() {
      var row = ticketRows.itemAt(root.selected)
      if (!row) return
      var top = Math.min(listFlick.contentY, row.y)
      listFlick.contentY = Math.max(0, Math.max(top, Math.min(row.y, row.y + row.height - listFlick.height)))
    })
  }

  // osTicket's columns are the administrator's choice and in any language, so
  // dates and priorities are told by how they look.
  function isDate(value) { return /^\d{1,4}[\/.\-]\d{1,2}[\/.\-]\d{1,4}\b/.test(value) }
  function urgency(value) {
    if (/^(emergency|emergenza|critical|critica|urgent|urgente)$/i.test(value)) return 2
    if (/^(high|alta|alto)$/i.test(value)) return 1
    if (/^(normal|normale|low|bassa|basso|media|medium)$/i.test(value)) return 0
    return -1
  }
  function urgencyColor(level) {
    return level === 2 ? Commons.Color.urgent : level === 1 ? Commons.Color.warning : Commons.Color.popups.text
  }
  function parts(fields) {
    var out = { date: "", priority: "", level: -1, status: "", rest: [] }
    for (var i = 0; i < fields.length; i++) {
      var value = fields[i].value, level = urgency(value)
      if (!out.date && isDate(value)) out.date = value
      else if (!out.status && /^(stato|status|statut|estado)$/i.test(fields[i].label)) out.status = value
      else if (level >= 0 && out.level < 0) { out.level = level; out.priority = value }
      else out.rest.push(value)
    }
    return out
  }

  function refreshCounts() {
    if (!root.loggedIn && !root.resumed) {
      root.resumed = true
      poller.send({ cmd: "resume" }, function(reply) {
        if (reply.ok) root.savedLogin = reply.saved === true
        if (reply.ok && reply.code) root.view = "code"
        root.refreshCounts()
      })
      return
    }
    poller.send({ cmd: "counts" }, function() { statusFile.reload() })
  }

  // --- bar ------------------------------------------------------------------

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  FileView {
    id: statusFile
    path: Quickshell.env("XDG_RUNTIME_DIR") + "/osticket-bar-status.json"
    printErrors: false
    watchChanges: true
    onFileChanged: reload()
    onLoaded: { try { root.shared = JSON.parse(text()) } catch (e) {} }
  }

  // osTicket itself recounts every five minutes at most.
  Timer { interval: 300000; running: true; repeat: true; triggeredOnStart: true; onTriggered: root.refreshCounts() }
  Timer { id: debounce; interval: 500; onTriggered: { root.page = 1; root.loadList() } }

  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.counter !== "" ? "󰔖 " + root.counter : "󰔖"
    opacity: root.loggedIn ? 1 : 0.55
    tooltipText: {
      if (!root.loggedIn) return strings.t("tooltip.login")
      var lines = root.queues.filter(function(q) { return q.name.indexOf(" › ") < 0 && root.countOf(q.id) !== "" })
        .slice(0, 8).map(function(q) { return q.name.replace(/[<>&]/g, " ") + ": " + root.countOf(q.id) })
      return lines.length ? lines.join("\n") : strings.t("title")
    }
    onPressed: root.toggle()
  }

  // --- panel ----------------------------------------------------------------

  component PlainText: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.caption
  }
  component Badge: Rectangle {
    property alias text: badgeText.text
    property color tint: Commons.Color.popups.text
    property bool strong: false
    implicitWidth: badgeText.implicitWidth + Style.space(14)
    implicitHeight: badgeText.implicitHeight + Style.space(6)
    radius: Style.cornerRadius
    color: Qt.alpha(tint, strong ? 0.28 : 0.1)
    PlainText { id: badgeText; anchors.centerIn: parent; font.bold: parent.strong }
  }
  component Attachments: Flow {
    width: parent.width
    spacing: Style.space(6)
    visible: root.attached.length > 0
    Repeater {
      model: root.attached
      Choice {
        required property var modelData
        required property int index
        fontSize: Style.font.bodySmall
        iconText: "󰅖"
        text: modelData.name
        tooltipText: strings.t("attach.remove")
        onClicked: root.dropFile(index)
      }
    }
  }
  component AttachButtons: Row {
    spacing: Style.space(8)
    Choice { iconText: "󰏢"; text: strings.t("attach"); enabled: !root.busy; onClicked: root.pickFiles() }
    Choice { iconText: "󰆒"; text: strings.t("paste"); enabled: !root.busy; onClicked: root.pasteImage() }
  }
  component Action: PanelActionButton { foreground: Commons.Color.popups.text }
  component Choice: Button {
    foreground: Commons.Color.popups.text
    fontSize: Style.font.body
    bordered: true
    horizontalPadding: Style.space(10)
    verticalPadding: Style.space(4)
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    yielding: root.picking
    focusTarget: root.view === "setup" ? addressField : root.view === "form" ? (personField.visible ? personField : formKeys)
      : root.view === "login" ? (userField.text ? passwordField : userField)
      : root.view === "code" ? codeField : root.view === "ticket" ? editor : searchField
    contentWidth: panel.fittedContentWidth(Style.space(820))
    contentHeight: panel.fittedContentHeight(column.implicitHeight)
    readonly property real room: availableCardHeight - verticalContentInset

    Column {
      id: column
      width: parent.width
      spacing: Style.space(12)

      // Title and tools
      Item {
        width: parent.width
        height: Math.max(heading.implicitHeight, tools.height)

        Action {
          id: backButton
          anchors.left: parent.left
          anchors.top: parent.top
          visible: root.view === "ticket" || root.view === "form"
          iconText: Commons.I18n.rightToLeft ? "󰁔" : "󰁍"
          tooltipText: strings.t("back")
          onClicked: if (root.view === "form") root.leaveForm(); else root.back()
        }
        Column {
          id: heading
          anchors.left: backButton.visible ? backButton.right : parent.left
          anchors.leftMargin: backButton.visible ? Style.space(8) : 0
          anchors.right: tools.left
          anchors.rightMargin: Style.space(8)
          anchors.verticalCenter: parent.verticalCenter
          PlainText {
            width: parent.width
            text: root.view === "ticket" && root.ticket ? root.ticket.subject : root.view === "form" && root.form ? root.form.title : strings.t("title")
            font.pixelSize: Style.font.heading
            font.bold: true
            wrapMode: Text.Wrap
            maximumLineCount: 2
            elide: Text.ElideRight
          }
          Flow {
            width: parent.width
            topPadding: Style.space(6)
            spacing: Style.space(6)
            visible: root.view === "ticket" && !!root.ticket
            // osTicket's table of details starts with the status and the priority.
            Badge { text: root.ticket ? root.ticket.heading : "" }
            Badge {
              visible: text !== ""
              strong: true
              tint: Commons.Color.accent
              text: root.ticket && root.ticket.info.length > 0 ? root.ticket.info[0].value : ""
            }
            Badge {
              readonly property int level: root.urgency(text)
              visible: level >= 0
              strong: level > 0
              tint: root.urgencyColor(level)
              text: root.ticket && root.ticket.info.length > 1 ? root.ticket.info[1].value : ""
            }
          }
        }
        Row {
          id: tools
          anchors.right: parent.right
          anchors.top: parent.top
          visible: root.view === "list" || root.view === "ticket"
          Choice {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.view === "list"
            iconText: "󰐕"
            text: strings.t("new")
            enabled: !root.busy
            onClicked: root.openNew("")
          }
          Action {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.view === "ticket"
            iconText: "󰐪"
            tooltipText: strings.t("print")
            onClicked: if (root.ticket) root.ask({ cmd: "print", id: root.ticket.id }, function(reply) { root.say(strings.t("saved").replace("%1", function() { return reply.path })); root.openPath(reply.path) })
          }
          Action {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.view === "ticket" && !!root.ticket && root.ticket.canClaim
            iconText: "󰀄"
            tooltipText: strings.t("claim")
            onClicked: root.pending = { cmd: "claim", question: strings.t("confirm.claim") }
          }
          Action {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.view === "ticket"
            iconText: root.showDetails ? "󰅃" : "󰅀"
            tooltipText: strings.t("details")
            onClicked: { root.showDetails = !root.showDetails; threadFlick.settle = false; if (root.showDetails) threadFlick.contentY = 0; else threadFlick.toEnd() }
          }
          Action {
            anchors.verticalCenter: parent.verticalCenter
            visible: root.view === "ticket"
            iconText: "󰏌"
            tooltipText: strings.t("browser")
            onClicked: if (root.ticket && /^https?:\/\//.test(root.ticket.url)) { root.openPath(root.ticket.url); root.close() }
          }
          Action {
            anchors.verticalCenter: parent.verticalCenter
            iconText: "󰑐"
            tooltipText: strings.t("refresh")
            onClicked: if (root.view === "ticket" && root.ticket) root.loadTicket(root.ticket.id); else root.loadList()
          }
          Action {
            visible: root.savedLogin
            anchors.verticalCenter: parent.verticalCenter
            iconText: "󰌾"
            tooltipText: strings.t("forget")
            onClicked: root.forgetSaved()
          }
          Action {
            anchors.verticalCenter: parent.verticalCenter
            iconText: "󰍃"
            tooltipText: strings.t("logout")
            onClicked: root.logOut()
          }
        }
      }

      // The server's address, asked the first time
      Column {
        width: parent.width
        spacing: Style.space(8)
        visible: root.view === "setup"
        PlainText { width: parent.width; text: strings.t("setup.hint"); font.pixelSize: Style.font.body; opacity: 0.75; wrapMode: Text.WordWrap }
        TextField {
          id: addressField
          width: parent.width
          foreground: Commons.Color.popups.text
          placeholderText: "https://ticket.example.org"
          maximumLength: 300
          onAccepted: root.setUp()
          Keys.onEscapePressed: root.close()
        }
        Row {
          spacing: Style.space(8)
          Choice { text: strings.t("setup.save"); enabled: !root.busy; onClicked: root.setUp() }
          Choice { visible: root.queues.length > 0; text: strings.t("no"); onClicked: { root.view = "login"; root.say(""); root.focusView() } }
        }
      }

      // Login
      Column {
        width: parent.width
        spacing: Style.space(8)
        visible: root.view === "login"
        PlainText { width: parent.width; text: strings.t("login.hint"); opacity: 0.65; wrapMode: Text.WordWrap }
        TextField {
          id: userField
          width: parent.width
          foreground: Commons.Color.popups.text
          placeholderText: strings.t("login.user")
          maximumLength: 200
          KeyNavigation.tab: passwordField
          onAccepted: passwordField.forceActiveFocus()
          Keys.onEscapePressed: root.close()
        }
        TextField {
          id: passwordField
          width: parent.width
          foreground: Commons.Color.popups.text
          placeholderText: strings.t("login.password")
          password: true
          maximumLength: 500
          KeyNavigation.backtab: userField
          onAccepted: root.logIn()
          Keys.onEscapePressed: root.close()
        }
        Row {
          spacing: Style.space(8)
          Choice { text: strings.t("login.enter"); enabled: !root.busy; onClicked: root.logIn() }
          Choice { text: strings.t("setup.change"); bordered: false; onClicked: { root.view = "setup"; root.say(""); root.focusView() } }
        }
        Choice {
          text: (root.remember ? "☑ " : "☐ ") + strings.t("remember")
          bordered: false
          onClicked: root.remember = !root.remember
        }
        Choice {
          visible: root.savedLogin
          text: strings.t("forget")
          bordered: false
          onClicked: root.forgetSaved()
        }
      }

      // Second factor
      Column {
        width: parent.width
        spacing: Style.space(8)
        visible: root.view === "code"
        PlainText { width: parent.width; text: strings.t("code.hint"); opacity: 0.65; wrapMode: Text.WordWrap }
        TextField {
          id: codeField
          width: parent.width
          foreground: Commons.Color.popups.text
          placeholderText: strings.t("code.field")
          maximumLength: 40
          onAccepted: root.sendCode()
          Keys.onEscapePressed: root.close()
        }
        Row {
          spacing: Style.space(8)
          Choice { text: strings.t("code.enter"); enabled: !root.busy; onClicked: root.sendCode() }
          Choice { text: strings.t("code.restart"); enabled: !root.busy; onClicked: root.logOut() }
        }
      }

      // Search and queues
      Column {
        width: parent.width
        spacing: Style.space(8)
        visible: root.view === "list"
        TextField {
          id: searchField
          width: parent.width
          foreground: Commons.Color.popups.text
          placeholderText: strings.t("search")
          maximumLength: 200
          selectByMouse: true
          onTextChanged: { root.query = text; debounce.restart() }
          Keys.onPressed: function(event) {
            if (event.key === Qt.Key_Escape) { if (text) text = ""; else root.close() }
            else if (event.key === Qt.Key_Down) root.move(1)
            else if (event.key === Qt.Key_Up) root.move(-1)
            else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
              if (debounce.running) { root.page = 1; root.loadList() }
              else if (!root.busy && root.list.tickets[root.selected]) root.loadTicket(root.list.tickets[root.selected].id)
            } else return
            event.accepted = true
          }
        }
        Repeater {
          model: 4
          Flow {
            id: tabs
            required property int index
            readonly property var entries: root.level(index)
            width: parent.width
            spacing: Style.space(6)
            visible: entries.length > 0
            Repeater {
              model: tabs.entries
              Choice {
                required property var modelData
                readonly property string count: root.countOf(modelData.id)
                readonly property string label: modelData.name.split(" › ").pop()
                text: count === "" ? label : label + "  " + count
                fontSize: tabs.index > 0 ? Style.font.bodySmall : Style.font.body
                bordered: tabs.index === 0
                selected: root.trail[tabs.index] === label
                onClicked: { root.pick(modelData.id); root.focusView() }
              }
            }
          }
        }
      }

      PlainText {
        width: parent.width
        wrapMode: Text.Wrap
        visible: text !== ""
        opacity: root.message ? 1 : 0.65
        color: root.message && root.messageIsError ? Commons.Color.urgent : Commons.Color.popups.text
        text: root.message ? root.message
          : root.busy ? strings.t("loading")
          : root.view === "list" && root.list.tickets.length === 0 ? strings.t("empty") : ""
      }

      // Tickets
      Flickable {
        id: listFlick
        width: parent.width
        height: Math.min(listColumn.implicitHeight, panel.room * 0.7)
        visible: root.view === "list" && root.list.tickets.length > 0
        contentWidth: width
        contentHeight: listColumn.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        WheelScroll { flickable: listFlick }

        Column {
          id: listColumn
          width: listFlick.width
          spacing: Style.space(6)
          Repeater {
            id: ticketRows
            model: root.list.tickets
            Rectangle {
              id: row
              required property var modelData
              required property int index
              readonly property var info: root.parts(modelData.fields)
              readonly property bool current: index === root.selected
              width: listColumn.width
              height: rowText.implicitHeight + Style.space(20)
              radius: Style.cornerRadius
              color: current ? Style.selectedFill : rowMouse.containsMouse ? Style.hoverFill : Style.normalFill
              MouseArea {
                id: rowMouse
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: { root.selected = row.index; root.loadTicket(row.modelData.id) }
              }
              Rectangle {
                width: Style.space(4)
                height: parent.height
                radius: Style.cornerRadius
                color: row.info.level > 0 ? root.urgencyColor(row.info.level) : Commons.Color.accent
                opacity: row.info.level > 0 || row.current ? 1 : 0.35
              }
              Column {
                id: rowText
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: Style.space(16)
                anchors.rightMargin: Style.space(12)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(6)
                PlainText {
                  width: parent.width
                  text: row.modelData.subject
                  font.pixelSize: Style.font.title
                  font.bold: true
                  wrapMode: Text.Wrap
                  maximumLineCount: 2
                  elide: Text.ElideRight
                }
                Item {
                  width: parent.width
                  height: numberBadge.implicitHeight
                  Badge { id: numberBadge; anchors.verticalCenter: parent.verticalCenter; text: "#" + row.modelData.number }
                  Badge {
                    id: statusBadge
                    anchors.left: numberBadge.right
                    anchors.leftMargin: Style.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    visible: text !== ""
                    strong: true
                    tint: Commons.Color.accent
                    text: row.info.status
                  }
                  Badge {
                    id: levelBadge
                    anchors.left: statusBadge.visible ? statusBadge.right : numberBadge.right
                    anchors.leftMargin: Style.space(6)
                    anchors.verticalCenter: parent.verticalCenter
                    visible: row.info.level > 0
                    strong: true
                    tint: root.urgencyColor(row.info.level)
                    text: row.info.priority
                  }
                  PlainText {
                    anchors.left: levelBadge.visible ? levelBadge.right : statusBadge.visible ? statusBadge.right : numberBadge.right
                    anchors.leftMargin: Style.space(10)
                    anchors.right: dateText.left
                    anchors.rightMargin: Style.space(10)
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.info.rest.join("  ·  ")
                    font.pixelSize: Style.font.body
                    opacity: 0.85
                    elide: Text.ElideRight
                  }
                  PlainText {
                    id: dateText
                    anchors.right: parent.right
                    anchors.verticalCenter: parent.verticalCenter
                    text: row.info.date
                    font.pixelSize: Style.font.body
                    opacity: 0.7
                  }
                }
              }
            }
          }
        }
      }

      Row {
        spacing: Style.space(8)
        visible: root.view === "list" && (root.page > 1 || root.list.more === true)
        Choice { text: strings.t("previous"); enabled: root.page > 1 && !root.busy; onClicked: { root.page--; root.loadList() } }
        PlainText {
          anchors.verticalCenter: parent.verticalCenter
          text: strings.t("page").arg(Commons.I18n.formatNumber(root.page))
        }
        Choice { text: strings.t("next"); enabled: root.list.more === true && !root.busy; onClicked: { root.page++; root.loadList() } }
      }

      // One ticket: its details and what was written
      Flickable {
        id: threadFlick
        width: parent.width
        height: Math.min(thread.implicitHeight, Math.max(Style.space(120), panel.room - composer.height - heading.implicitHeight - Style.space(70)))
        visible: root.view === "ticket"
        contentWidth: width
        contentHeight: thread.implicitHeight
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        // Stays at the newest message while its pictures arrive, until scrolled.
        property bool settle: false
        function toEnd() { Qt.callLater(function() { threadFlick.contentY = Math.max(0, threadFlick.contentHeight - threadFlick.height) }) }
        onContentHeightChanged: if (settle) toEnd()
        onHeightChanged: if (settle) toEnd()
        onMovementStarted: settle = false
        WheelScroll { flickable: threadFlick }
        WheelHandler { onWheel: function(event) { threadFlick.settle = false; event.accepted = false } }

        Column {
          id: thread
          width: threadFlick.width
          spacing: Style.space(12)

          Grid {
            width: parent.width
            visible: root.showDetails
            columns: 2
            columnSpacing: Style.space(16)
            rowSpacing: Style.space(6)
            Repeater {
              model: root.ticket ? root.ticket.info : []
              Row {
                id: info
                required property var modelData
                width: (thread.width - Style.space(16)) / 2
                spacing: Style.space(6)
                PlainText { id: infoLabel; width: Style.space(130); text: info.modelData.label; font.pixelSize: Style.font.body; opacity: 0.65; elide: Text.ElideRight }
                PlainText {
                  width: parent.width - infoLabel.width - parent.spacing
                  text: (info.modelData.edit ? "󰏫 " : "") + (info.modelData.value || "—")
                  font.pixelSize: Style.font.body
                  elide: Text.ElideRight
                  color: info.modelData.edit && editMouse.containsMouse ? Commons.Color.accent : Commons.Color.popups.text
                  MouseArea {
                    id: editMouse
                    anchors.fill: parent
                    enabled: !!info.modelData.edit
                    hoverEnabled: true
                    cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                    onClicked: root.openAction(info.modelData.edit)
                  }
                }
              }
            }
          }

          Repeater {
            model: root.ticket ? root.ticket.entries : []
            Rectangle {
              id: entry
              required property var modelData
              readonly property bool ours: modelData.kind === "response"
              readonly property bool isNote: modelData.kind === "note"
              readonly property color tint: ours ? Commons.Color.accent : isNote ? Commons.Color.warning : Commons.Color.popups.text
              // Ours stand to the right of what the user wrote, as in a chat.
              x: ours || isNote ? Style.space(48) : 0
              width: thread.width - Style.space(48)
              height: entryColumn.implicitHeight + Style.space(24)
              radius: Style.cornerRadius
              color: Qt.alpha(tint, ours || isNote ? 0.13 : 0.07)
              Rectangle {
                width: Style.space(4)
                height: parent.height
                radius: Style.cornerRadius
                color: entry.tint
                opacity: entry.ours || entry.isNote ? 1 : 0.5
              }
              Column {
                id: entryColumn
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.leftMargin: Style.space(16)
                anchors.rightMargin: Style.space(14)
                anchors.verticalCenter: parent.verticalCenter
                spacing: Style.space(10)
                Item {
                  width: parent.width
                  height: whoText.implicitHeight
                  PlainText {
                    id: whoText
                    anchors.left: parent.left
                    anchors.right: whenText.left
                    anchors.rightMargin: Style.space(8)
                    text: (entry.ours ? "󰒊  " : entry.isNote ? "󰎛  " : "󰀄  ") + entry.modelData.who + (entry.isNote ? "  ·  " + strings.t("note") : "")
                    font.pixelSize: Style.font.body
                    font.bold: true
                    elide: Text.ElideRight
                  }
                  PlainText { id: whenText; anchors.right: parent.right; text: entry.modelData.when; opacity: 0.7 }
                }
                TextEdit {
                  width: parent.width
                  textFormat: TextEdit.PlainText
                  text: entry.modelData.text
                  visible: text !== ""
                  readOnly: true
                  selectByMouse: true
                  wrapMode: TextEdit.Wrap
                  color: Commons.Color.popups.text
                  selectionColor: Style.selectionFillFor(Commons.Color.popups.text, Commons.Color.accent)
                  selectedTextColor: Commons.Color.popups.text
                  font.family: Style.font.family
                  font.pixelSize: Style.font.title
                }
                Repeater {
                  model: entry.modelData.files
                  Column {
                    id: file
                    required property var modelData
                    readonly property string path: root.images[modelData.url] || ""
                    width: entryColumn.width
                    spacing: Style.space(4)
                    Image {
                      visible: status === Image.Ready
                      source: file.path ? "file://" + file.path : ""
                      asynchronous: true
                      // Never larger than it is, nor than fits.
                      width: Math.min(implicitWidth, entryColumn.width, Style.space(300) * implicitWidth / Math.max(1, implicitHeight))
                      height: width * implicitHeight / Math.max(1, implicitWidth)
                      fillMode: Image.PreserveAspectFit
                      MouseArea {
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        onClicked: { root.openPath(file.path); root.close() }
                      }
                    }
                    Row {
                      visible: !file.modelData.inline || !file.path
                      width: parent.width
                      spacing: Style.space(6)
                      Choice {
                        width: Math.min(implicitWidth, parent.width - saveButton.width - parent.spacing)
                        leftAlign: true
                        iconText: /\.pdf$/i.test(file.modelData.name) ? "󰈦" : file.modelData.image ? "󰋩" : /\.(docx?|odt|rtf)$/i.test(file.modelData.name) ? "󰈬"
                          : /\.(xlsx?|ods|csv)$/i.test(file.modelData.name) ? "󰈛" : "󰏢"
                        text: file.modelData.name || strings.t("image")
                        tooltipText: strings.t("open")
                        onClicked: root.lookAt(file.modelData)
                      }
                      Action { id: saveButton; anchors.verticalCenter: parent.verticalCenter; iconText: "󰇚"; tooltipText: strings.t("download"); onClicked: root.download(file.modelData) }
                    }
                  }
                }
              }
            }
          }
        }
      }

      // Answering and changing the status
      Column {
        id: composer
        width: parent.width
        spacing: Style.space(8)
        visible: root.view === "ticket" && !!root.ticket

        PlainText {
          width: parent.width
          visible: !!root.ticket && root.ticket.draft !== "" && !root.noting
          text: strings.t("draft")
          color: Commons.Color.urgent
          wrapMode: Text.WordWrap
        }

        Flow {
          width: parent.width
          spacing: Style.space(8)
          visible: !!root.ticket && (root.ticket.canReply || root.ticket.canNote)
          Choice { visible: !!root.ticket && root.ticket.canReply; text: strings.t("reply"); selected: !root.noting; onClicked: { root.noting = false; root.pending = null; editor.forceActiveFocus() } }
          Choice { visible: !!root.ticket && root.ticket.canNote; text: strings.t("note"); selected: root.noting; onClicked: { root.noting = true; root.pending = null; editor.forceActiveFocus() } }
          AttachButtons { visible: !!root.ticket && root.ticket.canAttach }
          SearchableDropdown {
            visible: !!root.ticket && root.ticket.canned.length > 0
            width: Style.space(220)
            showLabel: false
            value: strings.t("canned")
            options: root.ticket ? root.ticket.canned.map(function(c) { return { value: c.id, label: c.name } }) : []
            onChanged: function(choice) { root.insertCanned(choice) }
          }
        }

        Attachments { visible: root.view === "ticket" && root.attached.length > 0 }

        BorderSurface {
          width: parent.width
          height: Math.min(Math.max(editor.implicitHeight, Style.space(56)), Style.space(180)) + Style.space(12)
          visible: !!root.ticket && (root.ticket.canReply || root.ticket.canNote)
          radius: Style.cornerRadius
          color: Style.normalFill
          borderSpec: Border.controlSpec(editor.activeFocus ? "focus" : "normal", Commons.Color.popups.text, Commons.Color.accent)
          Flickable {
            id: editorFlick
            anchors.fill: parent
            anchors.margins: Style.space(6)
            contentWidth: width
            contentHeight: editor.implicitHeight
            boundsBehavior: Flickable.StopAtBounds
            clip: true
            TextEdit {
              id: editor
              width: editorFlick.width
              height: Math.max(implicitHeight, editorFlick.height)
              textFormat: TextEdit.PlainText
              wrapMode: TextEdit.Wrap
              selectByMouse: true
              color: Commons.Color.popups.text
              selectionColor: Style.selectionFillFor(Commons.Color.popups.text, Commons.Color.accent)
              selectedTextColor: Commons.Color.popups.text
              font.family: Style.font.family
              font.pixelSize: Style.font.title
              onTextChanged: root.pending = null
              onCursorRectangleChanged: {
                var r = cursorRectangle
                if (r.y < editorFlick.contentY) editorFlick.contentY = r.y
                else if (r.y + r.height > editorFlick.contentY + editorFlick.height) editorFlick.contentY = r.y + r.height - editorFlick.height
              }
              Keys.onPressed: function(event) {
                if (event.key === Qt.Key_Escape) { if (root.pending) root.pending = null; else root.back() }
                else if ((event.key === Qt.Key_Return || event.key === Qt.Key_Enter) && (event.modifiers & Qt.ControlModifier)) {
                  // Again to confirm; holding the keys down does not count.
                  if (root.pending && !event.isAutoRepeat) root.act(root.pending)
                  else if (!root.pending) root.submit()
                }
                else return
                event.accepted = true
              }
              PlainText {
                visible: editor.text === ""
                text: root.noting ? strings.t("write.note") : strings.t("write.reply")
                font.pixelSize: Style.font.title
                opacity: 0.5
              }
            }
          }
        }

        Flow {
          width: parent.width
          spacing: Style.space(8)
          visible: !root.pending
          Choice {
            visible: !!root.ticket && (root.ticket.canReply || root.ticket.canNote)
            iconText: root.noting ? "󰎛" : "󰒊"
            text: root.noting ? strings.t("save.note") : strings.t("send")
            enabled: !root.busy && editor.text.trim() !== ""
            opacity: enabled ? 1 : 0.5
            onClicked: root.submit()
          }
          Choice {
            visible: !!root.ticket && root.ticket.statuses.length > 3
            iconText: root.showStatuses ? "󰅃" : "󰅀"
            text: strings.t("change.status")
            selected: root.showStatuses
            onClicked: { root.showStatuses = !root.showStatuses; root.showActions = false }
          }
          Choice {
            visible: !!root.ticket && root.ticket.actions.length > 0
            iconText: root.showActions ? "󰅃" : "󰅀"
            text: strings.t("actions")
            selected: root.showActions
            onClicked: { root.showActions = !root.showActions; root.showStatuses = false }
          }
          Repeater {
            model: root.ticket && root.showActions ? root.ticket.actions : []
            Choice {
              required property string modelData
              text: strings.t("action." + modelData)
              foreground: modelData === "status/delete" ? Commons.Color.urgent : Commons.Color.popups.text
              enabled: !root.busy
              onClicked: root.openAction(modelData)
            }
          }
          Repeater {
            model: !root.ticket || root.showActions || (root.ticket.statuses.length > 3 && !root.showStatuses) ? [] : root.ticket.statuses
            Choice {
              id: statusChoice
              required property var modelData
              text: "→ " + modelData.name
              enabled: !root.busy
              onClicked: root.pending = { cmd: "status", status: modelData.id,
                question: strings.t("confirm.status").replace("%1", function() { return statusChoice.modelData.name }) }
            }
          }
        }

        PlainText {
          width: parent.width
          visible: !!root.pending
          text: root.pending ? root.pending.question : ""
          font.pixelSize: Style.font.body
          wrapMode: Text.Wrap
        }
        Row {
          spacing: Style.space(8)
          visible: !!root.pending
          Choice { text: strings.t("yes"); selected: true; onClicked: root.act(root.pending) }
          Choice { text: strings.t("no"); onClicked: root.pending = null }
        }
      }

      // One of osTicket's forms, or a new ticket
      Column {
        width: parent.width
        spacing: Style.space(12)
        visible: root.view === "form" && !!root.form

        Item {
          id: formKeys
          width: 0
          height: 0
          Keys.onEscapePressed: root.leaveForm()
        }

        PlainText {
          width: parent.width
          visible: text !== ""
          text: root.form ? root.form.text : ""
          color: root.form && root.form.action === "status/delete" ? Commons.Color.urgent : Commons.Color.popups.text
          font.pixelSize: Style.font.title
          wrapMode: Text.Wrap
        }

        Flickable {
          id: formFlick
          width: parent.width
          height: Math.min(formColumn.implicitHeight, panel.room * 0.72)
          contentWidth: width
          contentHeight: formColumn.implicitHeight
          boundsBehavior: Flickable.StopAtBounds
          clip: true
          WheelScroll { flickable: formFlick }

          Column {
            id: formColumn
            width: formFlick.width
            spacing: Style.space(10)

            // Who the ticket is for, or who to add
            Column {
              width: parent.width
              spacing: Style.space(6)
              visible: !!root.form && root.form.kind !== "action"
              PlainText { text: strings.t("user"); font.pixelSize: Style.font.body; font.bold: true }
              TextField {
                id: personField
                width: parent.width
                visible: root.view === "form" && !!root.form && root.form.kind !== "action"
                foreground: Commons.Color.popups.text
                placeholderText: strings.t("user.search")
                maximumLength: 200
                onTextEdited: { root.person = { id: "", email: "", name: "" }; peopleTimer.restart() }
                Keys.onEscapePressed: root.leaveForm()
                Timer { id: peopleTimer; interval: 400; onTriggered: root.findPeople() }
              }
              Repeater {
                model: root.person.email ? [] : root.people
                Choice {
                  required property var modelData
                  width: formColumn.width
                  leftAlign: true
                  bordered: false
                  text: modelData.name + "   " + modelData.email
                  onClicked: root.choosePerson(modelData)
                }
              }
            }

            component FormField: Column {
              id: cell
              required property var modelData
              readonly property string kind: modelData.type
              width: formColumn.width
              spacing: Style.space(6)
              PlainText {
                width: parent.width
                visible: cell.kind !== "check"
                text: cell.modelData.label + (cell.modelData.required ? " *" : "") + (cell.kind === "date" ? "   " + strings.t("date.hint") : "")
                font.pixelSize: Style.font.body
                font.bold: true
                elide: Text.ElideRight
              }
              Loader {
                width: parent.width
                sourceComponent: cell.kind === "select" ? selectInput : cell.kind === "area" ? areaInput : cell.kind === "check" ? checkInput : lineInput
              }
              Component {
                id: lineInput
                TextField {
                  foreground: Commons.Color.popups.text
                  placeholderText: cell.modelData.hint
                  maximumLength: 1000
                  Component.onCompleted: text = String(root.formValues[cell.modelData.name] || "")
                  onTextEdited: root.setValue(cell.modelData.name, text)
                  onAccepted: if (root.form.kind === "action") root.sendForm()
                  Keys.onEscapePressed: root.leaveForm()
                }
              }
              Component {
                id: selectInput
                SearchableDropdown {
                  showLabel: false
                  value: String(root.formValues[cell.modelData.name] === undefined ? "" : root.formValues[cell.modelData.name])
                  options: cell.modelData.options
                  onChanged: function(choice) {
                    root.setValue(cell.modelData.name, choice)
                    if (cell.modelData.name === "topicId" && root.form.kind === "new") root.openNew(choice)
                  }
                }
              }
              Component {
                id: checkInput
                Choice {
                  readonly property bool on: root.formValues[cell.modelData.name] === true
                  leftAlign: true
                  bordered: false
                  iconText: on ? "󰄲" : "󰄱"
                  text: cell.modelData.label
                  onClicked: root.setValue(cell.modelData.name, !on)
                }
              }
              Component {
                id: areaInput
                BorderSurface {
                  height: Math.max(area.implicitHeight, Style.space(72)) + Style.space(12)
                  radius: Style.cornerRadius
                  color: Style.normalFill
                  borderSpec: Border.controlSpec(area.activeFocus ? "focus" : "normal", Commons.Color.popups.text, Commons.Color.accent)
                  TextEdit {
                    id: area
                    anchors.fill: parent
                    anchors.margins: Style.space(6)
                    textFormat: TextEdit.PlainText
                    wrapMode: TextEdit.Wrap
                    selectByMouse: true
                    color: Commons.Color.popups.text
                    selectionColor: Style.selectionFillFor(Commons.Color.popups.text, Commons.Color.accent)
                    selectedTextColor: Commons.Color.popups.text
                    font.family: Style.font.family
                    font.pixelSize: Style.font.title
                    Component.onCompleted: text = String(root.formValues[cell.modelData.name] || "")
                    onTextChanged: if (activeFocus) root.setValue(cell.modelData.name, text)
                    Keys.onEscapePressed: root.leaveForm()
                  }
                }
              }
            }

            Repeater { model: root.form ? root.form.fields : []; FormField {} }
            Repeater { model: root.form && root.form.extra ? root.form.extra : []; FormField {} }
            Attachments { visible: root.view === "form" && root.attached.length > 0 }
          }
        }

        Flow {
          width: parent.width
          spacing: Style.space(8)
          Choice {
            selected: true
            enabled: !root.busy
            text: !root.form ? "" : root.form.kind === "new" ? strings.t("create") : root.form.submit || strings.t("setup.save")
            foreground: root.form && root.form.action === "status/delete" ? Commons.Color.urgent : Commons.Color.popups.text
            onClicked: root.sendForm()
          }
          Choice { text: strings.t("no"); onClicked: root.leaveForm() }
          AttachButtons { visible: !!root.form && root.form.kind === "new" && root.form.canAttach === true }
        }
      }
    }
  }
}
