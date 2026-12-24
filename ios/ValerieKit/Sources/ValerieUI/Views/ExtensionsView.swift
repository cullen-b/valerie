#if canImport(UIKit)
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

/// Your extensions: their buttons for the page that's open, what's installed, and adding more. By itself or inside Settings.
struct ExtensionsView: View {
    /// Buttons act on the page, which Settings isn't about.
    var showsButtons = false
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    var body: some View {
        let desk = browser.extensions!
        Form {
            let buttons = showsButtons ? desk.buttons : []
            if !buttons.isEmpty {
                Section { ForEach(buttons) { b in button(b) } } header: { Text("On This Page").textCase(nil) }.listRowBackground(look.tile)
            }

            Section {
                if desk.list.isEmpty { Text("Extensions change pages or add tools to them. The ones you add show up here.").foregroundStyle(look.dim) }
                ForEach(desk.list) { e in
                    NavigationLink { ExtensionDetail(id: e.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: e.title).foregroundStyle(look.text)
                            Text(verbatim: e.on ? e.version : "Off").font(.footnote).foregroundStyle(look.dim)
                        }
                    }
                }
            } header: { if !desk.list.isEmpty { Text("Installed").textCase(nil) } } footer: { if !desk.list.isEmpty { Text("Only on this \(UIDevice.current.localizedModel).") } }
            .listRowBackground(look.tile)

            Section {
                Button { picking = true } label: { working("Add from a .zip File…", desk.adding == "file") }.disabled(desk.adding != nil)
            } footer: { if let t = desk.trouble { Text(verbatim: t).foregroundStyle(.red) } }
            .listRowBackground(look.tile)

            Section {
                if let t = desk.offersTrouble {
                    Text(verbatim: t).foregroundStyle(look.dim)
                    Button("Try Again") { Task { await desk.readOffers() } }
                } else if !desk.offersRead {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for extensions…").foregroundStyle(look.dim) }
                } else if desk.offers.isEmpty {
                    Text("No extensions here yet. Ones that people share for Valerie will show up.").foregroundStyle(look.dim)
                }
                ForEach(desk.offers) { o in offer(o, desk) }
            } header: { Text("Marketplace").textCase(nil) }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Extensions").navigationBarTitleDisplayMode(.inline)
        .task { if !desk.offersRead { await desk.readOffers() } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip]) { if let file = try? $0.get() { desk.add(file: file) } }
        .sheet(item: Binding(get: { desk.asking }, set: { if $0 == nil, let q = desk.asking { desk.answer(q, yes: false) } })) { q in
            ExtensionQuestionSheet(question: q).environment(browser).environment(\.look, look).tint(look.accentText).preferredColorScheme(look.scheme)
        }
    }

    /// Its popup is a sheet too, which has to wait until this one is gone.
    private func button(_ b: ExtensionButton) -> some View {
        Button {
            dismiss()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                browser.extensions.press(b.id)
            }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let i = b.icon { Image(uiImage: i).resizable().scaledToFit() } else { Image(systemName: "puzzlepiece.extension").foregroundStyle(look.accentText) }
                }
                .frame(width: 24, height: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: b.title).foregroundStyle(look.text)
                    if b.label != b.title { Text(verbatim: b.label).font(.footnote).lineLimit(2).foregroundStyle(look.dim) }
                }
                Spacer(minLength: 8)
                if !b.badge.isEmpty { Text(verbatim: b.badge).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(look.accentText) }
            }
            .contentShape(Rectangle())
        }
        .disabled(!b.enabled).accessibilityIdentifier("extension-button")
    }

    private func working(_ title: LocalizedStringKey, _ on: Bool) -> some View {
        HStack { Text(title); Spacer(); if on { ProgressView() } }
    }

    private func offer(_ o: ExtensionOffer, _ desk: ExtensionDesk) -> some View {
        let have = desk.list.first { $0.market == o.name }
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: o.title).foregroundStyle(look.text)
                if let d = o.description { Text(verbatim: d).font(.footnote).foregroundStyle(look.dim) }
                if let a = o.author { Text("By \(a)").font(.footnote).foregroundStyle(look.dim) }
            }
            Spacer(minLength: 8)
            if desk.adding == o.name {
                ProgressView()
            } else if have?.stamp == o.stamp {
                Text("Added").foregroundStyle(look.dim)
            } else {
                Button(have == nil ? "Add" : "Update") { desk.add(o) }.buttonStyle(.borderless).fontWeight(.semibold).disabled(desk.adding != nil)
                    .accessibilityLabel(have == nil ? "Add \(o.title)" : "Update \(o.title)")
            }
        }
    }
}

/// What it can read, before anything of it runs. Swiping this away is a no.
private struct ExtensionQuestionSheet: View {
    var question: ExtensionQuestion
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let e = question.new
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: e.title).font(.title3.weight(.semibold)).foregroundStyle(look.text)
                        if !e.summary.isEmpty { Text(verbatim: e.summary).foregroundStyle(look.dim) }
                    }
                    .accessibilityElement(children: .combine)
                } footer: { if e.market == nil { Text("It came from a file. Nobody checked it, so add it only if you trust who made it.") } }
                .listRowBackground(look.tile)
                AccessList(access: e.access, limits: question.limits)
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle(question.old == nil ? "Add Extension?" : "Update Extension?").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(question.old == nil ? "Don’t Add" : "Not Now") { browser.extensions.answer(question, yes: false) } }
                ToolbarItem(placement: .confirmationAction) { Button(question.old == nil ? "Add" : "Update") { browser.extensions.answer(question, yes: true) }.accessibilityIdentifier("extension-yes") }
            }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}

private struct AccessList: View {
    var access: [String]
    var limits: [String]
    @Environment(\.look) private var look

    var body: some View {
        Section {
            ForEach(access, id: \.self) { Text(verbatim: $0).foregroundStyle(look.text) }
        } header: { Text("It Can").textCase(nil) } footer: { Text("It never gets Valerie’s own data, such as your sync key or list of passwords. On pages that it can read, it sees what’s filled in.") }
        .listRowBackground(look.tile)
        if !limits.isEmpty {
            Section { ForEach(limits, id: \.self) { Text(verbatim: $0).foregroundStyle(look.dim) } } header: { Text("Doesn’t Work Here").textCase(nil) }.listRowBackground(look.tile)
        }
    }
}

private struct ExtensionDetail: View {
    var id: String
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var limits: [String] = []
    @State private var options = false
    @State private var removing = false

    var body: some View {
        let desk = browser.extensions!
        Form {
            if let e = desk.list.first(where: { $0.id == id }) {
                Section {
                    Toggle("On", isOn: Binding(get: { e.on }, set: { desk.set(id, on: $0) }))
                    Toggle("Allow in Private Tabs", isOn: Binding(get: { e.inPrivate }, set: { desk.set(id, inPrivate: $0) })).disabled(!e.on)
                    if options, e.on { Button("Options") { desk.openOptions(id) } }
                } footer: { Text("In private tabs it sees those pages too, and could send on what it reads.") }
                .listRowBackground(look.tile)
                AccessList(access: e.access, limits: limits)
                Section {
                    if !e.version.isEmpty { LabeledContent("Version") { Text(verbatim: e.version) } }
                    LabeledContent("From") { Text(e.market == nil ? "A file" : "The marketplace") }
                }
                .listRowBackground(look.tile)
                Section {
                    Button("Remove Extension", role: .destructive) { removing = true }
                        .confirmationDialog("Remove \(e.title)?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove", role: .destructive) { dismiss(); desk.remove(id) }
                        } message: { Text("What it saved on this \(UIDevice.current.localizedModel) goes with it.") }
                }
                .listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle(desk.list.first { $0.id == id }?.title ?? "").navigationBarTitleDisplayMode(.inline)
        .onAppear { (limits, options) = (desk.limits(id), desk.hasOptions(id)) }
    }
}
#endif
#if canImport(UIKit)
import SwiftUI
import UniformTypeIdentifiers
import ValerieCore

/// Your extensions: their buttons for the page that's open, what's installed, and adding more. By itself or inside Settings.
struct ExtensionsView: View {
    /// Buttons act on the page, which Settings isn't about.
    var showsButtons = false
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false

    var body: some View {
        let desk = browser.extensions!
        Form {
            let buttons = showsButtons ? desk.buttons : []
            if !buttons.isEmpty {
                Section { ForEach(buttons) { b in button(b) } } header: { Text("On This Page").textCase(nil) }.listRowBackground(look.tile)
            }

            Section {
                if desk.list.isEmpty { Text("Extensions change pages or add tools to them. The ones you add show up here.").foregroundStyle(look.dim) }
                ForEach(desk.list) { e in
                    NavigationLink { ExtensionDetail(id: e.id) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: e.title).foregroundStyle(look.text)
                            Text(verbatim: e.on ? e.version : "Off").font(.footnote).foregroundStyle(look.dim)
                        }
                    }
                }
            } header: { if !desk.list.isEmpty { Text("Installed").textCase(nil) } } footer: { if !desk.list.isEmpty { Text("Only on this \(UIDevice.current.localizedModel).") } }
            .listRowBackground(look.tile)

            Section {
                Button { picking = true } label: { working("Add from a .zip File…", desk.adding == "file") }.disabled(desk.adding != nil)
            } footer: { if let t = desk.trouble { Text(verbatim: t).foregroundStyle(.red) } }
            .listRowBackground(look.tile)

            Section {
                if let t = desk.offersTrouble {
                    Text(verbatim: t).foregroundStyle(look.dim)
                    Button("Try Again") { Task { await desk.readOffers() } }
                } else if !desk.offersRead {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for extensions…").foregroundStyle(look.dim) }
                } else if desk.offers.isEmpty {
                    Text("No extensions here yet. Ones that people share for Valerie will show up.").foregroundStyle(look.dim)
                }
                ForEach(desk.offers) { o in offer(o, desk) }
            } header: { Text("Marketplace").textCase(nil) }
            .listRowBackground(look.tile)
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle("Extensions").navigationBarTitleDisplayMode(.inline)
        .task { if !desk.offersRead { await desk.readOffers() } }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.zip]) { if let file = try? $0.get() { desk.add(file: file) } }
        .sheet(item: Binding(get: { desk.asking }, set: { if $0 == nil, let q = desk.asking { desk.answer(q, yes: false) } })) { q in
            ExtensionQuestionSheet(question: q).environment(browser).environment(\.look, look).tint(look.accentText).preferredColorScheme(look.scheme)
        }
    }

    /// Its popup is a sheet too, which has to wait until this one is gone.
    private func button(_ b: ExtensionButton) -> some View {
        Button {
            dismiss()
            Task {
                try? await Task.sleep(for: .milliseconds(450))
                browser.extensions.press(b.id)
            }
        } label: {
            HStack(spacing: 12) {
                Group {
                    if let i = b.icon { Image(uiImage: i).resizable().scaledToFit() } else { Image(systemName: "puzzlepiece.extension").foregroundStyle(look.accentText) }
                }
                .frame(width: 24, height: 24).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: b.title).foregroundStyle(look.text)
                    if b.label != b.title { Text(verbatim: b.label).font(.footnote).lineLimit(2).foregroundStyle(look.dim) }
                }
                Spacer(minLength: 8)
                if !b.badge.isEmpty { Text(verbatim: b.badge).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(look.accentText) }
            }
            .contentShape(Rectangle())
        }
        .disabled(!b.enabled).accessibilityIdentifier("extension-button")
    }

    private func working(_ title: LocalizedStringKey, _ on: Bool) -> some View {
        HStack { Text(title); Spacer(); if on { ProgressView() } }
    }

    private func offer(_ o: ExtensionOffer, _ desk: ExtensionDesk) -> some View {
        let have = desk.list.first { $0.market == o.name }
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: o.title).foregroundStyle(look.text)
                if let d = o.description { Text(verbatim: d).font(.footnote).foregroundStyle(look.dim) }
                if let a = o.author { Text("By \(a)").font(.footnote).foregroundStyle(look.dim) }
            }
            Spacer(minLength: 8)
            if desk.adding == o.name {
                ProgressView()
            } else if have?.stamp == o.stamp {
                Text("Added").foregroundStyle(look.dim)
            } else {
                Button(have == nil ? "Add" : "Update") { desk.add(o) }.buttonStyle(.borderless).fontWeight(.semibold).disabled(desk.adding != nil)
                    .accessibilityLabel(have == nil ? "Add \(o.title)" : "Update \(o.title)")
            }
        }
    }
}

/// What it can read, before anything of it runs. Swiping this away is a no.
private struct ExtensionQuestionSheet: View {
    var question: ExtensionQuestion
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look

    var body: some View {
        let e = question.new
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim: e.title).font(.title3.weight(.semibold)).foregroundStyle(look.text)
                        if !e.summary.isEmpty { Text(verbatim: e.summary).foregroundStyle(look.dim) }
                    }
                    .accessibilityElement(children: .combine)
                } footer: { if e.market == nil { Text("It came from a file. Nobody checked it, so add it only if you trust who made it.") } }
                .listRowBackground(look.tile)
                AccessList(access: e.access, limits: question.limits)
            }
            .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
            .navigationTitle(question.old == nil ? "Add Extension?" : "Update Extension?").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(question.old == nil ? "Don’t Add" : "Not Now") { browser.extensions.answer(question, yes: false) } }
                ToolbarItem(placement: .confirmationAction) { Button(question.old == nil ? "Add" : "Update") { browser.extensions.answer(question, yes: true) }.accessibilityIdentifier("extension-yes") }
            }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
        .presentationBackground { Backdrop().ignoresSafeArea() }
    }
}

private struct AccessList: View {
    var access: [String]
    var limits: [String]
    @Environment(\.look) private var look

    var body: some View {
        Section {
            ForEach(access, id: \.self) { Text(verbatim: $0).foregroundStyle(look.text) }
        } header: { Text("It Can").textCase(nil) } footer: { Text("It never gets Valerie’s own data, such as your sync key or list of passwords. On pages that it can read, it sees what’s filled in.") }
        .listRowBackground(look.tile)
        if !limits.isEmpty {
            Section { ForEach(limits, id: \.self) { Text(verbatim: $0).foregroundStyle(look.dim) } } header: { Text("Doesn’t Work Here").textCase(nil) }.listRowBackground(look.tile)
        }
    }
}

private struct ExtensionDetail: View {
    var id: String
    @Environment(Browser.self) private var browser
    @Environment(\.look) private var look
    @Environment(\.dismiss) private var dismiss
    @State private var limits: [String] = []
    @State private var options = false
    @State private var removing = false

    var body: some View {
        let desk = browser.extensions!
        Form {
            if let e = desk.list.first(where: { $0.id == id }) {
                Section {
                    Toggle("On", isOn: Binding(get: { e.on }, set: { desk.set(id, on: $0) }))
                    Toggle("Allow in Private Tabs", isOn: Binding(get: { e.inPrivate }, set: { desk.set(id, inPrivate: $0) })).disabled(!e.on)
                    if options, e.on { Button("Options") { desk.openOptions(id) } }
                } footer: { Text("In private tabs it sees those pages too, and could send on what it reads.") }
                .listRowBackground(look.tile)
                AccessList(access: e.access, limits: limits)
                Section {
                    if !e.version.isEmpty { LabeledContent("Version") { Text(verbatim: e.version) } }
                    LabeledContent("From") { Text(e.market == nil ? "A file" : "The marketplace") }
                }
                .listRowBackground(look.tile)
                Section {
                    Button("Remove Extension", role: .destructive) { removing = true }
                        .confirmationDialog("Remove \(e.title)?", isPresented: $removing, titleVisibility: .visible) {
                            Button("Remove", role: .destructive) { dismiss(); desk.remove(id) }
                        } message: { Text("What it saved on this \(UIDevice.current.localizedModel) goes with it.") }
                }
                .listRowBackground(look.tile)
            }
        }
        .scrollContentBackground(.hidden).background(Backdrop().ignoresSafeArea())
        .navigationTitle(desk.list.first { $0.id == id }?.title ?? "").navigationBarTitleDisplayMode(.inline)
        .onAppear { (limits, options) = (desk.limits(id), desk.hasOptions(id)) }
    }
}
#endif
