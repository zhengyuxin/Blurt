//
//  ContentView.swift
//  Blurt
//
//  Created by Zheng Yuxin on 2026/9/8.
//

import SwiftUI

struct ContentView: View {
    @Bindable var model: BlurtModel
    @Bindable var navigation: MainWindowNavigation

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 8) {
                Text("Blurt")
                    .font(.system(size: 16, weight: .semibold))
                    .padding(.horizontal, 18)
                    .padding(.top, 16)
                    .padding(.bottom, 4)
                List(selection: $navigation.selection) {
                    sidebarLabel("Dictate", symbol: "mic", selected: navigation.selection == .dictate)
                        .tag(MainDestination.dictate)
                        .accessibilityIdentifier("section-dictate")
                    sidebarLabel("History", symbol: "clock", selected: navigation.selection == .history)
                        .tag(MainDestination.history)
                        .accessibilityIdentifier("section-history")
                    sidebarLabel("Vocabulary", symbol: "text.book.closed", selected: navigation.selection == .vocabulary)
                        .tag(MainDestination.vocabulary)
                        .accessibilityIdentifier("section-vocabulary")
                    Section("Settings") {
                        ForEach(SettingsPage.allCases) { page in
                            sidebarLabel(page.rawValue, symbol: page.symbol, selected: navigation.selection == .settings(page))
                                .tag(MainDestination.settings(page))
                                .accessibilityIdentifier("settings-navigation-\(page)")
                        }
                    }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
            }
            .background(BlurtStyle.sidebar)
            .navigationSplitViewColumnWidth(min: 230, ideal: 250)
        } detail: {
            switch navigation.selection ?? .dictate {
            case .dictate:
                DictationView(model: model)
            case .history:
                HistoryView(model: model)
            case .vocabulary:
                VocabularyView(model: model)
            case .settings(let page):
                BlurtSettingsView(model: model, page: page)
                    .id(page)
            }
        }
        .overlay(alignment: .topLeading) {
            MainWindowRegistration(navigation: navigation)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
        }
        .frame(minWidth: 850, minHeight: 600)
        .safeAreaInset(edge: .top, spacing: 0) {
            if navigation.selection?.settingsPage == nil, let error = model.errorMessage {
                HStack(alignment: .top) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(error)
                        .textSelection(.enabled)
                    Spacer()
                    Button("Dismiss") { model.dismissError() }
                }
                .font(.callout)
                .padding(12)
                .background(Color.red.opacity(0.1))
                .accessibilityIdentifier("applicationError")
            }
        }
        .overlay(alignment: .bottom) {
            if navigation.selection?.settingsPage == nil, let notice = model.notice {
                Text(notice)
                    .font(.callout)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: Capsule())
                    .padding()
                    .allowsHitTesting(false)
            }
        }

    }

    private func sidebarLabel(_ title: String, symbol: String, selected: Bool) -> some View {
        Label(title, systemImage: symbol)
            .font(.system(size: 13, weight: selected ? .semibold : .regular))
            .padding(.vertical, 3)
    }
}
