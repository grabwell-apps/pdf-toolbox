import Foundation
import JavaScriptCore

/// Runs the JavaScript forms carry (T-A5.40, T-A5.78–T-A5.84) in a JavaScriptCore context with the objects form
/// scripts commonly use: `event`, `this.getField`, field properties, `app.alert`, `util.printf/printd/scand`,
/// `color`, `console` and the standard AF* functions (carried out by our own `FieldScript` code).
/// Script security (T-A5.80): there is no file, network or system access; calls that would need it are refused
/// and recorded in the console. A script runs for at most `timeLimit` seconds.
public final class JSFormHost: FormScriptHost {
    /// Shows a message from a script (app.alert); returns the button index the user chose (1 = OK, 2 = Cancel,
    /// 3 = No, 4 = Yes). The self-test supplies a recorder.
    public var alert: (_ message: String, _ title: String, _ icon: Int, _ buttons: Int) -> Int = { _, _, _, _ in 1 }
    /// app.beep.
    public var beep: () -> Void = {}
    /// Lines written with console.println, and refused calls.
    public private(set) var console: [String] = []
    /// Field property changes scripts made (hidden, readonly, colours…): name → property → value.
    public private(set) var propertyChanges: [String: [String: Any]] = [:]
    /// Set by `this.resetForm`, `this.print`, page navigation… for the app to carry out.
    public private(set) var requests: [String] = []
    public var timeLimit: TimeInterval = 2
    /// Folder-level scripts (T-A5.83) and the document's own scripts, run once before field events.
    public var startupScripts: [String] = []
    public var documentScripts: [String] = []
    /// Page count and current page for `this.numPages` / `this.pageNum`.
    public var pageCount = 1
    public var pageNum = 0
    public var documentTitle = ""
    public var documentPath = ""

    let vm = JSVirtualMachine()!
    var ctx: JSContext!
    weak var session: FormSession?
    var started = false

    public init() {}

    public func clearConsole() { console = [] }
    public func clearRequests() { requests = [] }
    /// The property changes scripts made since the last call (and forgets them).
    public func takePropertyChanges() -> [String: [String: Any]] { defer { propertyChanges = [:] }; return propertyChanges }

    func setUp(_ s: FormSession) {
        if ctx != nil, session === s { return }
        session = s
        ctx = JSContext(virtualMachine: vm)
        ctx.exceptionHandler = { [weak self] _, ex in self?.console.append("Error: " + (ex?.toString() ?? "")) }
        let host = self

        let println: @convention(block) (JSValue) -> Void = { v in host.console.append(v.toString()) }
        let alert: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> Int = { a, icon, buttons, title in
            var msg = a.toString() ?? "", t = "", ic = icon.isUndefined ? 0 : Int(icon.toInt32()), b = buttons.isUndefined ? 0 : Int(buttons.toInt32())
            if a.isObject, !a.isString, a.hasProperty("cMsg") {
                msg = a.forProperty("cMsg").toString()
                if a.hasProperty("nIcon") { ic = Int(a.forProperty("nIcon").toInt32()) }
                if a.hasProperty("nType") { b = Int(a.forProperty("nType").toInt32()) }
                if a.hasProperty("cTitle") { t = a.forProperty("cTitle").toString() }
            } else if !title.isUndefined { t = title.toString() }
            return host.alert(msg, t, ic, b)
        }
        let beep: @convention(block) () -> Void = { host.beep() }
        let refused: @convention(block) (String) -> Void = { what in host.console.append(String(format: L("Refused: “%@” needs a permission form scripts don’t have here."), what)) }
        let request: @convention(block) (String) -> Void = { what in host.requests.append(what) }

        // Fields: read and write values and properties through the session.
        let getValue: @convention(block) (String) -> JSValue = { name in
            let v = host.session?.value(name) ?? .none
            if case .list(let l) = v { return JSValue(object: l, in: host.ctx) }
            let text = v.text
            if let fl = host.session?.field(name), fl.kind == .text || fl.kind == .comboBox, let n = Double(text), !text.isEmpty,
               text.trimmingCharacters(in: .whitespaces) == text { return JSValue(double: n, in: host.ctx) }
            return JSValue(object: text, in: host.ctx)
        }
        let setValue: @convention(block) (String, JSValue) -> Void = { name, v in
            guard let s = host.session, s.field(name) != nil else { return }
            let fv: FieldValue
            if v.isArray, let arr = v.toArray() { fv = .list(arr.map { "\($0)" }) }
            else if let fl = s.field(name), fl.kind.isButton { fv = .state(v.toString()) }
            else if v.isNumber { fv = .text(FormSession.numberText(v.toDouble())) }
            else if v.isNull || v.isUndefined { fv = .text("") }
            else { fv = .text(v.toString()) }
            s.set([name: fv], calculate: false)
        }
        let fieldInfo: @convention(block) (String) -> JSValue = { name in
            guard let fl = host.session?.field(name) else { return JSValue(nullIn: host.ctx) }
            let type: String
            switch fl.kind {
            case .text: type = "text"; case .checkBox: type = "checkbox"; case .radio: type = "radiobutton"
            case .pushButton: type = "button"; case .comboBox: type = "combobox"; case .listBox: type = "listbox"; case .signature: type = "signature"
            }
            let info: [String: Any] = ["name": fl.name, "type": type, "readonly": fl.isReadOnly, "required": fl.isRequired,
                                       "page": fl.widgets.first?.page ?? 0, "numItems": fl.options.count,
                                       "items": fl.options.map { [$0.export, $0.display] },
                                       "defaultValue": fl.defaultValue.text, "exportValues": fl.onStates,
                                       "hidden": fl.widgets.first?.isHidden ?? false, "charLimit": fl.maxLength ?? 0,
                                       "multiline": fl.flags.contains(.multiline), "password": fl.flags.contains(.password),
                                       "userName": fl.tooltip ?? "", "textSize": fl.textStyle.size]
            return JSValue(object: info, in: host.ctx)
        }
        let setProp: @convention(block) (String, String, JSValue) -> Void = { name, prop, v in
            host.propertyChanges[name, default: [:]][prop] = v.toObject() ?? NSNull()
        }
        let children: @convention(block) (String) -> [String] = { name in
            host.session?.form.fields.map(\.name).filter { $0 == name || $0.hasPrefix(name + ".") } ?? []
        }
        let fieldNames: @convention(block) () -> [String] = { host.session?.form.fields.map(\.name) ?? [] }

        // Standard functions carried out natively.
        let afFormat: @convention(block) (String, String) -> String = { call, value in FieldScript.parse(call)?.format(value).text ?? value }
        let afRed: @convention(block) (String, String) -> Bool = { call, value in FieldScript.parse(call)?.format(value).red ?? false }
        let afAccept: @convention(block) (String, String, String) -> Bool = { call, current, change in FieldScript.parse(call)?.accepts(change: change, in: current) ?? true }
        let afCommit: @convention(block) (String, String, String) -> String = { call, value, name in FieldScript.parse(call)?.commitError(value, fieldName: name) ?? "" }
        let afValidate: @convention(block) (String, String) -> String = { call, value in FieldScript.parse(call)?.validationError(value) ?? "" }
        let afCalc: @convention(block) (String) -> JSValue = { call in
            guard let s = host.session, let r = FieldScript.parse(call)?.calculate(s.numbers) else { return JSValue(undefinedIn: host.ctx) }
            return JSValue(double: r, in: host.ctx)
        }
        let makeNumber: @convention(block) (JSValue) -> JSValue = { v in
            if v.isNumber { return v }
            if let n = FieldScript.number(from: v.toString() ?? "") { return JSValue(double: n, in: host.ctx) }
            return JSValue(nullIn: host.ctx)
        }
        let printd: @convention(block) (String, JSValue) -> String = { fmt, d in
            let date = d.toDate() ?? Date()
            return FieldScript.formatDate(date, fmt)
        }
        let scand: @convention(block) (String, String) -> JSValue = { fmt, s in
            guard let d = FieldScript.parseDate(s, format: fmt) else { return JSValue(nullIn: host.ctx) }
            return JSValue(object: d, in: host.ctx)
        }

        let natives: [String: Any] = ["println": println, "alert": alert, "beep": beep, "refused": refused, "request": request,
                                      "getValue": getValue, "setValue": setValue, "fieldInfo": fieldInfo, "setProp": setProp,
                                      "children": children, "fieldNames": fieldNames, "afFormat": afFormat, "afRed": afRed,
                                      "afAccept": afAccept, "afCommit": afCommit, "afValidate": afValidate, "afCalc": afCalc,
                                      "makeNumber": makeNumber, "printd": printd, "scand": scand]
        let n = JSValue(newObjectIn: ctx)!
        for (k, v) in natives { n.setObject(v, forKeyedSubscript: k as NSString) }
        ctx.setObject(n, forKeyedSubscript: "__native" as NSString)
        ctx.evaluateScript(JSFormHost.prelude)
        ctx.setObject(pageCount, forKeyedSubscript: "__numPages" as NSString)
        ctx.evaluateScript("this.numPages = __numPages; this.pageNum = \(pageNum); this.documentFileName = \(JSFormHost.quote(documentTitle)); this.path = \(JSFormHost.quote(documentPath));")
        for s in startupScripts + documentScripts { _ = evaluate(s) }
    }

    public static func quote(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: [s])
        return data.flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// Runs code with the time limit; returns the result or nil after an error or timeout.
    @discardableResult func evaluate(_ code: String) -> JSValue? {
        JSFormHost.setTimeLimit(JSContextGetGroup(ctx.jsGlobalContextRef), timeLimit)
        let r = ctx.evaluateScript(code)
        return ctx.exception == nil ? r : nil
    }

    public func run(_ script: String, event: FormEvent, session s: FormSession) -> FormEventResult {
        setUp(s)
        ctx.exception = nil
        var shown: [String] = []
        let previous = alert
        alert = { m, t, i, b in shown.append(m); return previous(m, t, i, b) }
        defer { alert = previous }
        let ev: [String: Any] = ["name": event.name.rawValue, "type": event.name == .open || event.name == .pageOpen || event.name == .pageClose ? "Doc" : "Field",
                                 "targetName": event.target, "value": event.value, "change": event.change, "willCommit": event.willCommit,
                                 "rc": true, "selStart": event.value.count, "selEnd": event.value.count]
        ctx.setObject(ev, forKeyedSubscript: "__ev" as NSString)
        _ = evaluate("__beginEvent(__ev);")
        // The script runs with `this` = the document and `event.target` = the field.
        let wrapped = "(function(){ " + script + "\n}).call(this);"
        let ok = evaluate(wrapped) != nil
        let out = ctx.evaluateScript("__endEvent()")
        var r = FormEventResult()
        r.accepted = ok ? (out?.forProperty("rc").toBool() ?? true) : true
        if let v = out?.forProperty("value"), !v.isUndefined, !v.isNull {
            r.value = v.isNumber ? FormSession.numberText(v.toDouble()) : v.toString()
            if r.value == event.value { r.value = nil }
        }
        if let c = out?.forProperty("textColor"), c.isArray, let arr = c.toArray() as? [NSNumber] { r.textColor = arr.map(\.doubleValue) }
        r.alerts = shown
        return r
    }

    /// Runs a document-level action (Open, Page Open/Close, a button's mouse-up script…).
    @discardableResult public func runAction(_ script: String, event: FormEvent, session: FormSession) -> FormEventResult {
        run(script, event: event, session: session)
    }

    /// The JavaScript console's Run (T-A5.82): evaluates code and returns its result or error text.
    public func console(_ code: String, session s: FormSession) -> String {
        setUp(s)
        ctx.exception = nil
        let r = evaluate(code)
        if let ex = ctx.exception { return "Error: " + (ex.toString() ?? "") }
        return r.map { $0.isUndefined ? "undefined" : ($0.toString() ?? "") } ?? ""
    }

    /// The objects scripts see. Written for this app; names follow the public form-script reference.
    static let prelude = #"""
    var __e = null;
    var event = {};
    function __beginEvent(e) { __e = e; event = { name: e.name, type: e.type, value: e.value, change: e.change, willCommit: e.willCommit,
      rc: true, selStart: e.selStart, selEnd: e.selEnd, target: getField(e.targetName), targetName: e.targetName, textColor: undefined }; }
    function __endEvent() { var tc = event.target && event.target.__textColor ? event.target.__textColor : undefined;
      var r = { rc: event.rc !== false, value: event.value, textColor: tc ? tc.slice(1) : undefined }; __e = null; return r; }
    var color = { transparent: ["T"], black: ["G", 0], white: ["G", 1], red: ["RGB", 1, 0, 0], green: ["RGB", 0, 1, 0], blue: ["RGB", 0, 0, 1],
      cyan: ["CMYK", 1, 0, 0, 0], magenta: ["CMYK", 0, 1, 0, 0], yellow: ["CMYK", 0, 0, 1, 0], dkGray: ["G", 0.25], gray: ["G", 0.5], ltGray: ["G", 0.75],
      equal: function(a, b) { return JSON.stringify(a) === JSON.stringify(b); }, convert: function(c, s) { return c; } };
    var style = { ch: "check", cr: "cross", di: "diamond", ci: "circle", st: "star", sq: "square" };
    var border = { s: "solid", b: "beveled", d: "dashed", i: "inset", u: "underline" };
    var display = { visible: 0, hidden: 1, noPrint: 2, noView: 3 };
    var position = { textOnly: 0, iconOnly: 1, iconTextV: 2, textIconV: 3, iconTextH: 4, textIconH: 5, overlay: 6 };
    var highlight = { n: "none", i: "invert", p: "push", o: "outline" };
    var scaleHow = { proportional: 0, anamorphic: 1 }; var scaleWhen = { always: 0, never: 1, tooBig: 2, tooSmall: 3 };
    var console = { println: function(s) { __native.println(String(s)); }, show: function() {}, hide: function() {}, clear: function() {} };
    function Field(name) { this.name = name; var i = __native.fieldInfo(name); this.__info = i || {}; this.type = this.__info.type; }
    Object.defineProperty(Field.prototype, "value", { get: function() { return __native.getValue(this.name); },
      set: function(v) { __native.setValue(this.name, v); } });
    Object.defineProperty(Field.prototype, "valueAsString", { get: function() { var v = __native.getValue(this.name); return v === null || v === undefined ? "" : String(v); } });
    ["readonly", "required", "hidden", "display", "textColor", "fillColor", "strokeColor", "borderStyle", "lineWidth", "textSize", "textFont",
     "userName", "alignment", "charLimit", "multiline", "password", "doNotScroll", "doNotSpellCheck", "comb", "editable", "style",
     "buttonPosition", "defaultValue", "exportValues", "rotation", "print"].forEach(function(p) {
      Object.defineProperty(Field.prototype, p, { get: function() { return this["__" + p] !== undefined ? this["__" + p] : this.__info[p]; },
        set: function(v) { this["__" + p] = v; __native.setProp(this.name, p, v); } });
    });
    Object.defineProperty(Field.prototype, "page", { get: function() { return this.__info.page; } });
    Object.defineProperty(Field.prototype, "numItems", { get: function() { return this.__info.numItems; } });
    Field.prototype.getItemAt = function(i, exp) { var it = this.__info.items[i]; return it ? (exp === false ? it[1] : it[0]) : ""; };
    Field.prototype.getArray = function() { return __native.children(this.name).filter(function(n) { return n !== this.name; }, this).map(function(n) { return new Field(n); }); };
    Field.prototype.isBoxChecked = function(i) { var v = __native.getValue(this.name); var e = this.__info.exportValues; return e && e[i] !== undefined ? v === e[i] : v !== "Off" && v !== ""; };
    Field.prototype.checkThisBox = function(i, b) { var e = this.__info.exportValues; __native.setValue(this.name, b === false ? "Off" : (e && e[i]) || "Yes"); };
    Field.prototype.setFocus = function() { __native.request("focus:" + this.name); };
    Field.prototype.setItems = function(a) { __native.setProp(this.name, "items", a); };
    Field.prototype.clearItems = function() { __native.setProp(this.name, "items", []); };
    Field.prototype.setAction = function(t, s) { __native.setProp(this.name, "action:" + t, s); };
    Field.prototype.buttonImportIcon = function() { __native.request("icon:" + this.name); return 0; };
    function getField(n) { var i = __native.fieldInfo(n); if (i === null && __native.children(n).length === 0) return null; return new Field(n); }
    this.getField = getField;
    this.getNthFieldName = function(i) { return __native.fieldNames()[i]; };
    Object.defineProperty(this, "numFields", { get: function() { return __native.fieldNames().length; } });
    this.resetForm = function(f) { __native.request("reset:" + JSON.stringify(f || [])); };
    this.calculateNow = function() { __native.request("calculate"); };
    this.print = function() { __native.request("print"); };
    this.mailForm = function() { __native.request("mail"); };
    this.submitForm = function(u) { __native.request("submit:" + (typeof u === "string" ? u : (u && u.cURL) || "")); };
    this.importAnFDF = function() { __native.refused("importAnFDF"); };
    this.exportAsFDF = function() { __native.request("exportFDF"); };
    this.getURL = function() { __native.refused("getURL"); };
    this.saveAs = function() { __native.refused("saveAs"); };
    function __spawn(n, p, r, o) {
        __native.request("spawn:" + JSON.stringify({ name: String(n), page: (p === undefined || p === null) ? 0 : Number(p), rename: r !== false, overlay: o !== false }));
    }
    this.spawnPageFromTemplate = function(t, p, r, o) { if (typeof t === "object" && t !== null) __spawn(t.cTemplate, t.nPage, t.bRename, t.bOverlay); else __spawn(t, p, r, o); };
    this.getTemplate = function(n) {
        return { name: n, spawn: function(p, r, o) { if (typeof p === "object" && p !== null) __spawn(n, p.nPage, p.bRename, p.bOverlay); else __spawn(n, p, r, o); } };
    };
    var app = { viewerType: "Exchange-Pro", viewerVersion: 21, platform: "MAC", language: "ENU", formsVersion: 21,
      alert: function(m, i, b, t) { return __native.alert(m, i, b, t); }, beep: function() { __native.beep(); },
      response: function(q) { __native.refused("app.response"); return null; },
      launchURL: function() { __native.refused("app.launchURL"); }, openDoc: function() { __native.refused("app.openDoc"); },
      execMenuItem: function(n) { __native.request("menu:" + n); }, setTimeOut: function() { __native.refused("app.setTimeOut"); return {}; },
      setInterval: function() { __native.refused("app.setInterval"); return {}; }, clearTimeOut: function() {}, clearInterval: function() {},
      trustedFunction: function(f) { return f; }, beginPriv: function() {}, endPriv: function() {},
      popUpMenu: function() { __native.refused("app.popUpMenu"); return null; }, popUpMenuEx: function() { __native.refused("app.popUpMenuEx"); return null; },
      execDialog: function() { __native.refused("app.execDialog"); return "cancel"; }, goBack: function() { __native.request("menu:GoBack"); },
      goForward: function() { __native.request("menu:GoForward"); } };
    app.thermometer = { begin: function() {}, end: function() {}, value: 0, duration: 0, cancelled: false };
    var util = {
      printf: function(f) { var a = Array.prototype.slice.call(arguments, 1), i = 0;
        return String(f).replace(/%([,0-9]*)(\.(\d+))?([dfsx%])/g, function(m, flags, p, prec, t) { if (t === "%") return "%"; var v = a[i++];
          if (t === "d") return String(Math.round(Number(v)));
          if (t === "f") { var s = Number(v).toFixed(prec === undefined ? 6 : Number(prec)); if (flags.indexOf(",") >= 0 && flags.indexOf(",1") < 0) { var parts = s.split("."); parts[0] = parts[0].replace(/\B(?=(\d{3})+(?!\d))/g, ","); s = parts.join("."); } return s; }
          if (t === "x") return Number(v).toString(16); return String(v); }); },
      printd: function(f, d) { return __native.printd(String(f), d); },
      scand: function(f, s) { return __native.scand(String(f), String(s)); },
      printx: function(f, s) { var o = "", j = 0; s = String(s); for (var k = 0; k < f.length; k++) { var c = f[k];
        if (c === "9") { while (j < s.length && !/[0-9]/.test(s[j])) j++; if (j < s.length) o += s[j++]; }
        else if (c === "A") { while (j < s.length && !/[A-Za-z]/.test(s[j])) j++; if (j < s.length) o += s[j++]; }
        else if (c === "X" || c === "?") { if (j < s.length) o += s[j++]; } else o += c; } return o; },
      crackURL: function() { __native.refused("util.crackURL"); return {}; } };
    function AFMakeNumber(v) { return __native.makeNumber(v); }
    function __call(n, a) { return n + "(" + Array.prototype.slice.call(a).map(function(x) { return JSON.stringify(x); }).join(",") + ")"; }
    function __fmt(n, a) { var c = __call(n, a); var r = __native.afFormat(c, String(event.value === undefined || event.value === null ? "" : event.value));
      if (event.target && __native.afRed(c, String(event.value))) event.target.__textColor = color.red; event.value = r; }
    function __key(n, a) { var c = __call(n, a);
      if (event.willCommit) { var m = __native.afCommit(c, String(event.value), event.targetName || ""); if (m) { app.alert(m); event.rc = false; } }
      else if (!__native.afAccept(c, String(event.value), String(event.change))) { event.rc = false; } }
    function AFNumber_Format() { __fmt("AFNumber_Format", arguments); } function AFNumber_Keystroke() { __key("AFNumber_Keystroke", arguments); }
    function AFPercent_Format() { __fmt("AFPercent_Format", arguments); } function AFPercent_Keystroke() { __key("AFPercent_Keystroke", arguments); }
    function AFDate_FormatEx() { __fmt("AFDate_FormatEx", arguments); } function AFDate_KeystrokeEx() { __key("AFDate_KeystrokeEx", arguments); }
    function AFDate_Format() { __fmt("AFDate_Format", arguments); } function AFDate_Keystroke() { __key("AFDate_Keystroke", arguments); }
    function AFTime_FormatEx() { __fmt("AFTime_FormatEx", arguments); } function AFTime_KeystrokeEx() { __key("AFTime_KeystrokeEx", arguments); }
    function AFTime_Format() { __fmt("AFTime_Format", arguments); } function AFTime_Keystroke() { __key("AFTime_Keystroke", arguments); }
    function AFSpecial_Format() { __fmt("AFSpecial_Format", arguments); } function AFSpecial_Keystroke() { __key("AFSpecial_Keystroke", arguments); }
    function AFSpecial_KeystrokeEx() { __key("AFSpecial_KeystrokeEx", arguments); if (!event.willCommit) return; event.value = __native.afFormat(__call("AFSpecial_KeystrokeEx", arguments), String(event.value)); }
    function AFRange_Validate() { var m = __native.afValidate(__call("AFRange_Validate", arguments), String(event.value)); if (m) { app.alert(m); event.rc = false; } }
    function AFSimple_Calculate(op, list) { var names = typeof list === "string" ? list.split(",") : list;
      var r = __native.afCalc("AFSimple_Calculate(" + JSON.stringify(op) + "," + names.map(function(x) { return JSON.stringify(String(x).trim()); }).join(",") + ")");
      if (r !== undefined) event.value = r; }
    """#
}

extension JSFormHost {
    typealias SetLimit = @convention(c) (JSContextGroupRef?, Double, UnsafeRawPointer?, UnsafeMutableRawPointer?) -> Void
    /// JavaScriptCore's execution time limit (exported by the framework but not in its public headers): a script
    /// that runs longer is stopped with an exception. Without the symbol, scripts simply run.
    static let setLimitFunction: SetLimit? = {
        guard let h = dlopen("/System/Library/Frameworks/JavaScriptCore.framework/JavaScriptCore", RTLD_NOW),
              let sym = dlsym(h, "JSContextGroupSetExecutionTimeLimit") else { return nil }
        return unsafeBitCast(sym, to: SetLimit.self)
    }()
    static func setTimeLimit(_ group: JSContextGroupRef?, _ seconds: Double) { setLimitFunction?(group, seconds, nil, nil) }
}
