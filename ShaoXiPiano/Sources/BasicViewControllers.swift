import UIKit

// MARK: - 首页
final class HomeViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(white: 0.97, alpha: 1)
        title = "劭希评琴"

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 14
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.topAnchor, constant: 20),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor, constant: -20),
        ])

        let banner = UIView()
        banner.backgroundColor = UIColor(red: 0.92, green: 0.68, blue: 0.28, alpha: 1)
        banner.layer.cornerRadius = 12
        let bl = UILabel()
        bl.text = "⭐ 劭希评琴\n让孩子每一次练琴都有反馈"
        bl.numberOfLines = 0
        bl.textColor = .white
        bl.font = .boldSystemFont(ofSize: 20)
        bl.textAlignment = .center
        banner.addSubview(bl)
        bl.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            bl.topAnchor.constraint(equalTo: banner.topAnchor, constant: 24),
            bl.leadingAnchor.constraint(equalTo: banner.leadingAnchor, constant: 12),
            bl.trailingAnchor.constraint(equalTo: banner.trailingAnchor, constant: -12),
            bl.bottomAnchor.constraint(equalTo: banner.bottomAnchor, constant: -24),
        ])
        stack.addArrangedSubview(banner)

        // 最近练习
        let recs = ScoreStore.shared.allRecords()
        let recent = UILabel()
        recent.text = recs.isEmpty ? "还没有练习记录，去曲库选一首开始吧" : "最近练习：\(recs[0].songName)  \(String(format: "%.2f", recs[0].score)) 分"
        recent.numberOfLines = 0
        recent.font = .systemFont(ofSize: 16)
        stack.addArrangedSubview(recent)

        let startBtn = UIButton(type: .system)
        startBtn.setTitle("▶ 开始练琴", for: .normal)
        startBtn.titleLabel?.font = .boldSystemFont(ofSize: 18)
        startBtn.backgroundColor = UIColor(red: 0.85, green: 0.40, blue: 0.15, alpha: 1)
        startBtn.setTitleColor(.white, for: .normal)
        startBtn.layer.cornerRadius = 10
        startBtn.addTarget(self, action: #selector(gotoLibrary), for: .touchUpInside)
        stack.addArrangedSubview(startBtn)
    }

    @objc private func gotoLibrary() { tabBarController?.selectedIndex = 1 }
}

// MARK: - 曲库
final class LibraryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var songs: [Song] = []
    private var filtered: [Song] = []
    private var table: UITableView!
    private var search: UISearchBar!

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "曲库"
        view.backgroundColor = .white
        songs = Catalog.shared.songs
        filtered = songs

        search = UISearchBar(frame: .zero)
        search.placeholder = "搜索曲名/分类"
        search.delegate = self
        table = UITableView(frame: .zero)
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "song")

        let stack = UIStackView(arrangedSubviews: [search, table])
        stack.axis = .vertical
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { filtered.count }

    func tableView(_ t: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = t.dequeueReusableCell(withIdentifier: "song", for: ip)
        let s = filtered[ip.row]
        c.textLabel?.text = "\(s.name)  ·  ♩\(s.bpm)  ·  \(s.book)"
        c.accessoryType = .disclosureIndicator
        return c
    }

    func tableView(_ t: UITableView, didSelectRowAt ip: IndexPath) {
        t.deselectRow(at: ip, animated: true)
        let s = filtered[ip.row]
        let p = PracticeViewController()
        p.song = s
        navigationController?.pushViewController(p, animated: true)
    }
}

extension LibraryViewController: UISearchBarDelegate {
    func searchBar(_ bar: UISearchBar, textDidChange text: String) {
        let k = text.trimmingCharacters(in: .whitespaces)
        filtered = k.isEmpty ? songs : songs.filter { $0.name.contains(k) || $0.book.contains(k) }
        table.reloadData()
    }
}

// MARK: - 历史记录
final class HistoryViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    private var recs: [ScoreRecord] = []
    private var table: UITableView!

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        recs = ScoreStore.shared.allRecords()
        table?.reloadData()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = "练习记录"
        view.backgroundColor = .white
        recs = ScoreStore.shared.allRecords()
        table = UITableView(frame: .zero)
        table.dataSource = self
        table.delegate = self
        table.register(UITableViewCell.self, forCellReuseIdentifier: "rec")
        table.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(table)
        NSLayoutConstraint.activate([
            table.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            table.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            table.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            table.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    func tableView(_ t: UITableView, numberOfRowsInSection s: Int) -> Int { recs.count }

    func tableView(_ t: UITableView, cellForRowAt ip: IndexPath) -> UITableViewCell {
        let c = t.dequeueReusableCell(withIdentifier: "rec", for: ip)
        let r = recs[ip.row]
        c.textLabel?.text = "\(r.songName)  \(String(format: "%.2f", r.score)) 分"
        c.detailTextLabel?.text = "\(r.date)  命中\(r.ok)/\(r.total)  错\(r.wrong)  漏\(r.miss)"
        return c
    }

    func tableView(_ t: UITableView, didSelectRowAt ip: IndexPath) {
        t.deselectRow(at: ip, animated: true)
        let rv = ReviewViewController()
        rv.record = recs[ip.row]
        navigationController?.pushViewController(rv, animated: true)
    }
}

// MARK: - 我的
final class MineViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        title = "我的"
        view.backgroundColor = UIColor(white: 0.97, alpha: 1)
        let lb = UILabel()
        // 版本号跟 Info.plist 走，避免装机后「我的」页仍显示开发初期的 v1.0
        let ver = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        lb.text = "劭希评琴 v\(ver) iPad 版\n\n离线评琴 · 无需联网\n48 首曲库 · 逐音打分 · 回看红标"
        lb.numberOfLines = 0
        lb.textAlignment = .center
        lb.font = .systemFont(ofSize: 17)
        lb.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(lb)
        NSLayoutConstraint.activate([
            lb.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lb.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 40),
            lb.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            lb.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
        ])
    }
}
