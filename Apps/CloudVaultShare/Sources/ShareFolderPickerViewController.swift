import UIKit

/// 공유 항목을 받을 보관함 폴더를 고르는 피커입니다.
///
/// 루트·최근 사용 폴더·메인 앱이 게시한 보관함 폴더 스냅샷을 목록으로
/// 보여주고, 목록에 없는 폴더는 직접 입력으로 지정할 수 있습니다.
/// 선택 결과는 NFC 정규화된 절대 경로(`/`는 루트)로 돌려줍니다.
@MainActor
final class ShareFolderPickerViewController: UITableViewController {
    /// 폴더를 골랐을 때 호출됩니다. 인자는 정규화된 폴더 경로입니다.
    var onSelect: (@MainActor (String) -> Void)?

    private enum Section: Int, CaseIterable {
        case root
        case recent
        case snapshot
        case manual

        var title: String? {
            switch self {
            case .root:
                nil
            case .recent:
                "최근 사용한 폴더"
            case .snapshot:
                "보관함 폴더"
            case .manual:
                nil
            }
        }
    }

    private let selectedFolderPath: String
    private let recentFolderPaths: [String]
    private let snapshotFolderPaths: [String]

    init(selectedFolderPath: String) {
        self.selectedFolderPath = ShareFolderCatalog.normalizedFolderPath(selectedFolderPath)
        recentFolderPaths = ShareFolderCatalog.recentFolderPaths()
        snapshotFolderPaths = ShareFolderCatalog.snapshotFolderPaths()
        super.init(style: .insetGrouped)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:)는 사용하지 않습니다.")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "올릴 폴더 선택"
        navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: "취소",
            style: .plain,
            target: self,
            action: #selector(cancelTapped)
        )
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: "folder")
    }

    @objc private func cancelTapped() {
        dismiss(animated: true)
    }

    // MARK: - 목록 구성

    private func visibleSections() -> [Section] {
        Section.allCases.filter { section in
            switch section {
            case .root, .manual:
                true
            case .recent:
                !recentFolderPaths.isEmpty
            case .snapshot:
                !snapshotFolderPaths.isEmpty
            }
        }
    }

    private func folderPath(at indexPath: IndexPath) -> String? {
        switch visibleSections()[indexPath.section] {
        case .root:
            "/"
        case .recent:
            recentFolderPaths[indexPath.row]
        case .snapshot:
            snapshotFolderPaths[indexPath.row]
        case .manual:
            nil
        }
    }

    override func numberOfSections(in _: UITableView) -> Int {
        visibleSections().count
    }

    override func tableView(_: UITableView, numberOfRowsInSection section: Int) -> Int {
        switch visibleSections()[section] {
        case .root, .manual:
            1
        case .recent:
            recentFolderPaths.count
        case .snapshot:
            snapshotFolderPaths.count
        }
    }

    override func tableView(
        _: UITableView,
        titleForHeaderInSection section: Int
    ) -> String? {
        visibleSections()[section].title
    }

    override func tableView(
        _ tableView: UITableView,
        cellForRowAt indexPath: IndexPath
    ) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "folder", for: indexPath)
        var content = cell.defaultContentConfiguration()
        if let path = folderPath(at: indexPath) {
            content.text = ShareFolderCatalog.displayName(forFolderPath: path)
            content.image = UIImage(
                systemName: path == "/" ? "tray.full" : "folder"
            )
            cell.accessoryType = path == selectedFolderPath ? .checkmark : .none
            cell.accessibilityLabel = ShareFolderCatalog.displayName(forFolderPath: path)
            cell.accessibilityTraits = path == selectedFolderPath
                ? [.button, .selected]
                : [.button]
        } else {
            content.text = "폴더 경로 직접 입력"
            content.image = UIImage(systemName: "square.and.pencil")
            cell.accessoryType = .disclosureIndicator
            cell.accessibilityLabel = "폴더 경로 직접 입력"
            cell.accessibilityTraits = [.button]
        }
        cell.contentConfiguration = content
        return cell
    }

    override func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if let path = folderPath(at: indexPath) {
            onSelect?(path)
            dismiss(animated: true)
        } else {
            presentManualEntry()
        }
    }

    // MARK: - 직접 입력

    private func presentManualEntry() {
        let entry = ShareFolderManualEntryViewController(
            initialFolderPath: selectedFolderPath
        )
        entry.onSelect = { [weak self] path in
            guard let self else { return }
            onSelect?(path)
            dismiss(animated: true)
        }
        navigationController?.pushViewController(entry, animated: true)
    }
}

/// 목록에 없는 폴더 경로를 직접 입력하는 화면입니다.
@MainActor
final class ShareFolderManualEntryViewController: UIViewController {
    var onSelect: (@MainActor (String) -> Void)?

    private let initialFolderPath: String
    private let textField = UITextField()

    init(initialFolderPath: String) {
        self.initialFolderPath = initialFolderPath
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:)는 사용하지 않습니다.")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "폴더 경로 직접 입력"
        view.backgroundColor = .systemBackground
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: "선택",
            style: .done,
            target: self,
            action: #selector(selectTapped)
        )

        let guideLabel = UILabel()
        guideLabel.numberOfLines = 0
        guideLabel.font = .preferredFont(forTextStyle: .subheadline)
        guideLabel.adjustsFontForContentSizeCategory = true
        guideLabel.textColor = .secondaryLabel
        guideLabel.text = "예: /사진/2026 처럼 보관함 안 폴더 경로를 입력해 주세요. "
            + "비워 두면 보관함 루트에 올려요."

        textField.placeholder = "/ (보관함 루트)"
        textField.text = initialFolderPath == "/" ? "" : initialFolderPath
        textField.borderStyle = .roundedRect
        textField.clearButtonMode = .whileEditing
        textField.autocorrectionType = .no
        textField.autocapitalizationType = .none
        textField.accessibilityLabel = "올릴 폴더 경로"
        textField.accessibilityHint = "비워 두면 보관함 루트에 올려요."

        let stack = UIStackView(arrangedSubviews: [guideLabel, textField])
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.topAnchor,
                constant: 24
            ),
            stack.leadingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.leadingAnchor,
                constant: 24
            ),
            stack.trailingAnchor.constraint(
                equalTo: view.safeAreaLayoutGuide.trailingAnchor,
                constant: -24
            ),
        ])
        textField.becomeFirstResponder()
    }

    @objc private func selectTapped() {
        onSelect?(ShareFolderCatalog.normalizedFolderPath(textField.text))
    }
}
