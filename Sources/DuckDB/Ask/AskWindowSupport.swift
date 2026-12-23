// How asking sits in a database window. The window's two MODES stay what they are (the
// editor's side, which holds the database, and the terminal, which is handed the file); the
// editor's side has three SURFACES, Ask, SQL and Sheet, on the same open database. The switch
// in the toolbar shows all of them: Ask | SQL | Sheet | Terminal.
import AppKit
import Assistant
import DuckDBEngine
import Workbench

/// The editor's side of a window: the SQL editor with its results, and the conversation
/// over it. Both are in the window all the time (the editor's dividers are laid out whether
/// it shows or not); one of them is hidden.
@MainActor
final class SurfaceContainerViewController: NSViewController {
    let editor: NSViewController
    /// The conversations as tabs (AskAreaViewController.swift), and the view of the one in front.
    let askArea: AskAreaViewController?
    var ask: AskViewController? { askArea?.shown }
    /// A table as a spreadsheet (Sheet/SheetViewController.swift).
    let sheet: SheetViewController
    let services: AskServices
    private(set) var surface = WorkSurface.sql
    /// The person (or a saved state) has said which surface: a model that becomes ready later does not move the window.
    private var decided = false
    private let offer = NSVisualEffectView()
    private let offerLabel = WorkbenchTheme.label(size: 12, color: .secondaryLabelColor)
    private var offerHeight: NSLayoutConstraint!
    private var token: UUID?
    var onChange: () -> Void = {}
    var onShowModels: () -> Void = {}

    init(editor: NSViewController, model: DatabaseWindowModel, services: AskServices, syntax: SQLSyntax) {
        self.editor = editor
        self.services = services
        sheet = SheetViewController(model: model)
        askArea = services.isAvailable ? AskAreaViewController(model: model, services: services, syntax: syntax) : nil
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    var hasAsk: Bool { askArea != nil }

    override func loadView() {
        let root = NSView()
        addChild(editor)
        editor.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(editor.view)
        // The quiet offer of a model, over the SQL editor of a window that has none.
        offer.material = .headerView
        offer.blendingMode = .withinWindow
        offer.translatesAutoresizingMaskIntoConstraints = false
        let get = AskTheme.smallButton("Get a Model…", target: self, action: #selector(getModel(_:)))
        let close = NSButton(image: WorkbenchTheme.symbol("xmark", "Not now", size: 9, weight: .semibold), target: self, action: #selector(dismissOffer(_:)))
        close.isBordered = false
        close.contentTintColor = .tertiaryLabelColor
        close.toolTip = "Not now"
        let row = AskTheme.stack([offerLabel, get, close], vertical: false, spacing: 10, alignment: .centerY)
        offer.addSubview(row)
        root.addSubview(offer)
        offerHeight = offer.heightAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            offer.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            offer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            offer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            offerHeight,
            row.centerYAnchor.constraint(equalTo: offer.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: offer.leadingAnchor, constant: 14),
            row.trailingAnchor.constraint(lessThanOrEqualTo: offer.trailingAnchor, constant: -10),
            editor.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            editor.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            editor.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        editorTop = editor.view.topAnchor.constraint(equalTo: root.topAnchor)
        editorUnderOffer = editor.view.topAnchor.constraint(equalTo: offer.bottomAnchor)
        editorTop.isActive = true
        offer.isHidden = true
        if let askArea {
            addChild(askArea)
            askArea.view.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(askArea.view)
            askArea.view.pin(to: root)
            askArea.view.isHidden = true
            askArea.onShowModels = { [weak self] in self?.onShowModels() }
        }
        addChild(sheet)
        sheet.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(sheet.view)
        sheet.view.pin(to: root)
        sheet.view.isHidden = true
        view = root
        token = services.setup?.observe { [weak self] in self?.modelsChanged() }
    }
    private var editorTop: NSLayoutConstraint!
    private var editorUnderOffer: NSLayoutConstraint!

    /// What a window starts with: what it showed last, else by whether a model is ready
    /// (found out a moment after launch: until then a new window is the SQL editor).
    func showInitial(saved: String?) {
        _ = view
        guard hasAsk else { apply(WorkSurface.initial(saved: saved, modelReady: false, assistantAvailable: false)); return }
        decided = saved != nil || services.setup?.isLoaded == true
        apply(WorkSurface.initial(saved: saved, modelReady: services.opensNewWindowsAsking && services.setup?.activeModel != nil))
    }

    /// The person chose.
    func show(_ new: WorkSurface) {
        decided = true
        apply(new)
    }

    private func apply(_ new: WorkSurface) {
        _ = view
        let isNew = new != surface
        surface = hasAsk || new != .ask ? new : .sql
        askArea?.view.isHidden = surface != .ask
        editor.view.isHidden = surface != .sql
        sheet.view.isHidden = surface != .sheet
        if isNew, surface == .sheet { sheet.comesToFront() }
        reviewOffer()
        onChange()
    }

    private func modelsChanged() {
        if !decided, services.setup?.isLoaded == true {
            decided = true
            if services.opensNewWindowsAsking, services.setup?.activeModel != nil, surface == .sql { apply(.ask) }
        }
        reviewOffer()
    }

    private func reviewOffer() {
        let row = surface == .sql ? services.setup?.offer : nil
        let shows = row != nil
        if let row { offerLabel.stringValue = "\(AppName.display) can answer questions about your data with a model on this Mac (\(row.entry.name), \(ByteText.size(row.entry.downloadBytes)))." }
        guard shows == offer.isHidden else { return }
        offer.isHidden = !shows
        offerHeight.constant = shows ? 30 : 0
        editorTop.isActive = !shows
        editorUnderOffer.isActive = shows
    }
    var showsOfferForShots: Bool { !offer.isHidden }

    @objc private func getModel(_ sender: Any?) { onShowModels() }
    @objc private func dismissOffer(_ sender: Any?) { services.setup?.dismissOffer() }

    func focus() {
        switch surface {
        case .ask: askArea?.focus()
        case .sheet: sheet.focus()
        case .sql: break
        }
    }

    // MARK: the switch: Ask | SQL | Sheet | Terminal

    /// The surfaces there are, in the order of the switch; the terminal comes after them.
    private var surfaces: [WorkSurface] { hasAsk ? [.ask, .sql, .sheet] : [.sql, .sheet] }

    /// Makes a mode switch one with a segment for each surface (it was made with the two modes).
    func configure(_ control: NSSegmentedControl) {
        let small = control.controlSize == .small
        let segments: [(String, String, String)] = surfaces.map { surface in
            switch surface {
            case .ask: return ("bubble.left.and.text.bubble.right", "Ask", "Ask: questions about your data in plain language")
            case .sql: return (WindowChrome.switchSymbol(for: .editor), "SQL", "SQL: the editor, queries with their results")
            case .sheet: return (WindowChrome.sheetSymbol, "Sheet", "Sheet: a table as a spreadsheet, with formulas")
            }
        } + [(WindowChrome.switchSymbol(for: .terminal), "Terminal", "Terminal: the DuckDB command line client")]
        control.segmentCount = segments.count
        for (index, segment) in segments.enumerated() {
            control.setImage(WorkbenchTheme.symbol(segment.0, segment.1, size: small ? 11 : 13), forSegment: index)
            control.setToolTip(segment.2, forSegment: index)
            control.setWidth(small ? 30 : 36, forSegment: index)
        }
    }

    /// The segment for where the window is (or is going).
    func segment(for mode: WindowMode) -> Int {
        mode == .terminal ? surfaces.count : segment(of: surface)
    }
    func segment(of surface: WorkSurface) -> Int { surfaces.firstIndex(of: surface) ?? 0 }

    /// What a click on a segment asks for: the mode, and the surface when it is the editor's side.
    func choice(forSegment index: Int) -> (mode: WindowMode, surface: WorkSurface?) {
        surfaces.indices.contains(index) ? (.editor, surfaces[index]) : (.terminal, nil)
    }
}

extension DatabaseWindowController {
    /// What the conversation needs of the window (called once, when the window is made).
    func wireSurfaces() {
        let policy = environmentSettings.previewPolicy
        model.forEveryConversation { $0.basePolicy = policy }
        surfaces.onShowModels = { [weak self] in self?.showModels() }
        surfaces.askArea?.onOpenInEditor = { [weak self] sql in self?.openInSQLEditor(sql) }
        surfaces.sheet.onOpenInEditor = { [weak self] sql in self?.openInSQLEditor(sql) }
        model.sheet.onCatalogChange = { [weak self] in self?.model.refreshCatalog() }
        surfaces.askArea?.onOpen = { [weak self] in self?.onOpenFiles?() }
    }

    /// The Ask surface is what the window shows: ⌘T, ⌘W, ⌃⇥ and the tab commands of the
    /// menus are about its conversations, not about the query tabs.
    var isAsking: Bool { machine.mode == .editor && !machine.isSwitching && surfaces.hasAsk && surfaces.surface == .ask }

    /// The Sheet surface is what the window shows.
    var isSheet: Bool { machine.mode == .editor && !machine.isSwitching && surfaces.surface == .sheet }

    /// A table or view of the sidebar as a sheet.
    func openInSheet(_ path: [String]) {
        guard machine.mode == .editor, !machine.isSwitching, let target = TableSummaryTarget.find(path, in: model.catalog) else { NSSound.beep(); return }
        surfaces.show(.sheet)
        surfaces.sheet.open(target)
        surfaces.focus()
    }

    /// There are models to list (an assistant is plugged in), the window is not in the
    /// terminal's hands and has no sheet up.
    var canShowModels: Bool {
        surfaces.services.setup != nil && machine.mode == .editor && !machine.isSwitching && window.attachedSheet == nil
    }

    /// The list of models as a sheet on this window.
    func showModels() {
        guard let setup = surfaces.services.setup, window.attachedSheet == nil, let host = window.contentViewController else { return }
        // (The files are looked at again: one that was taken away or put there while the app ran is said as it is.)
        Task { await setup.reload() }
        let models = ModelsViewController(setup: setup)
        models.onDone = { [weak host, weak models] in
            guard let models else { return }
            models.detach()
            host?.dismiss(models)
        }
        host.presentAsSheet(models)
    }

    /// "Open in SQL Editor" from an answer: the statement in a new query tab, the editor in front.
    func openInSQLEditor(_ sql: String) {
        model.openInEditor(sql)
        surfaces.show(.sql)
        queryArea.editor?.focus()
    }
}
