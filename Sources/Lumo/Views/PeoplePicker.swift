import BellCore
import BellUI
import SwiftUI

/// GitLab users picked by searching the project's members: each one picked is a chip
/// with its × to take it off. ↑ ↓ move through the matches and Return takes the one
/// highlighted; with no member list, Return takes what was typed as usernames. Delete in
/// the empty field takes off the last chip, as in a mail's address field.
struct PeoplePicker: View {
    @Binding var selection: [String]
    /// What is typed and not yet taken: held by the form, so it can say so before sending.
    @Binding var query: String
    let members: [MergeRequestPublisher.Member]
    /// What the field is for, read out by VoiceOver in place of the prompt.
    let label: String
    let prompt: String
    /// Never offered, such as yourself as a reviewer.
    var excluded: Set<String> = []
    /// Offered with one click while nothing is typed, such as recent reviewers.
    var suggestions: [String] = []

    /// The match Return takes; the first until an arrow moves it.
    @ViewState private var highlighted = 0
    @FocusState private var focused: Bool

    private static let matchLimit = 6

    private var matches: [MergeRequestPublisher.Member] {
        guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return [] }
        return Array(members.filter { offered($0.username) && $0.matches(query) }.prefix(Self.matchLimit))
    }

    private var offeredSuggestions: [String] { suggestions.filter(offered) }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !selection.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(selection, id: \.self) { chip($0) }
                }
            }
            TextField(prompt, text: $query)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(label)
                .focused($focused)
                .onSubmit(addHighlighted)
                .onChange(of: query) { highlighted = 0 }
                .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { press in
                    guard press.modifiers.isEmpty, !matches.isEmpty else { return .ignored }
                    highlighted = Self.highlight(highlighted, by: press.key == .upArrow ? -1 : 1, count: matches.count)
                    return .handled
                }
                .onKeyPress(.delete) {
                    guard query.isEmpty, !selection.isEmpty else { return .ignored }
                    selection.removeLast()
                    return .handled
                }
            if !matches.isEmpty {
                matchList
            } else if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Text(members.isEmpty ? "回车添加用户名「\(query)」" : "项目成员里没有「\(query)」，回车按用户名添加")
                    .font(.rowDetail)
                    .foregroundStyle(.secondary)
            } else if !offeredSuggestions.isEmpty {
                FlowLayout(spacing: 6) {
                    Text("最近").font(.rowDetail).foregroundStyle(.secondary)
                    ForEach(offeredSuggestions, id: \.self) { username in
                        Button(displayName(username)) { add(username) }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .help(username)
                    }
                }
            }
        }
    }

    private var matchList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(matches.enumerated()), id: \.element.id) { index, member in
                Button { add(member.username) } label: {
                    HStack(spacing: 6) {
                        Text(member.name).lineLimit(1)
                        Text(member.username).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .font(.system(size: 13))
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(index == highlighted ? BellLayout.selectionFill : .clear,
                                in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(BellButtonStyle(radius: BellLayout.controlRadius))
                .accessibilityAddTraits(index == highlighted ? .isSelected : [])
            }
        }
        .padding(2)
        .background(BellLayout.insetFill, in: RoundedRectangle(cornerRadius: BellLayout.controlRadius, style: .continuous))
    }

    private func chip(_ username: String) -> some View {
        HStack(spacing: 4) {
            Text(displayName(username)).lineLimit(1)
            if members.contains(where: { $0.username == username }) {
                Text(username).foregroundStyle(.secondary).lineLimit(1)
            }
            Button { selection.removeAll { $0 == username } } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("移除 \(displayName(username))")
        }
        .font(.system(size: 12))
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(height: 22)
        .background(BellLayout.controlFill, in: Capsule())
    }

    private func displayName(_ username: String) -> String {
        members.first { $0.username == username }?.name ?? username
    }

    private func offered(_ username: String) -> Bool {
        !selection.contains(username) && !excluded.contains(username)
    }

    /// The highlight moved by `offset`, kept within the `count` matches.
    static func highlight(_ index: Int, by offset: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(index + offset, 0), count - 1)
    }

    private func addHighlighted() {
        let matches = matches
        if !matches.isEmpty {
            add(matches[min(highlighted, matches.count - 1)].username)
        } else {
            MergeRequestPublisher.usernames(query).filter(offered).forEach(add)
        }
    }

    private func add(_ username: String) {
        if offered(username) { selection.append(username) }
        query = ""
        focused = true
    }
}

/// Lays its views out in rows, wrapping to the next row when one is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews, width: proposal.width ?? .infinity)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.indices.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
