import Testing
@testable import RoomCore

struct FolderCategoryTests {
    private func subject(_ name: String = "thing", place: FolderPlace = .appCaches,
                         marks: Set<FolderMark> = []) -> FolderSubject {
        FolderSubject(name: name, path: "~/Library/Caches/\(name)", place: place, marks: marks)
    }

    private func words(_ kind: FolderKind, _ regenerates: FolderRegenerates = .unsure,
                       certainty: FolderCertainty = .possibly) -> FolderDescription {
        FolderDescription(kind: kind, regenerates: regenerates, certainty: certainty, fromModel: true)
    }

    @Test func everyKindHasAGroup() {
        #expect(FolderCategory.of(words(.cache)) == .cache)
        #expect(FolderCategory.of(words(.logs)) == .logs)
        #expect(FolderCategory.of(words(.buildOutput)) == .buildOutput)
        #expect(FolderCategory.of(words(.downloads)) == .downloads)
        #expect(FolderCategory.of(words(.models)) == .models)
        #expect(FolderCategory.of(words(.appState)) == .appData)
        #expect(FolderCategory.of(words(.userData)) == .yourFiles)
        #expect(FolderCategory.of(words(.unknown)) == .unknown)
        #expect(FolderCategory.of(nil) == .unknown)
    }

    @Test func documentsAndProjectsAreYourFilesWhateverTheKindSays() {
        var documents = words(.cache)
        documents.marksDocuments = true
        var project = words(.buildOutput)
        project.project = "Zig"
        #expect(FolderCategory.of(documents) == .yourFiles)
        #expect(FolderCategory.of(project) == .yourFiles)
    }

    @Test(arguments: [FolderKind.cache, .logs, .buildOutput, .downloads, .models])
    func junkCanBeOffered(_ kind: FolderKind) {
        #expect(FolderCategory.mayOffer(words(kind, .yes), subject(place: kind == .logs ? .logs : .appCaches)))
    }

    @Test(arguments: [FolderKind.cache, .downloads, .buildOutput, .models])
    func nothingButLogsIsOfferedUnlessItComesBack(_ kind: FolderKind) {
        #expect(!FolderCategory.mayOffer(words(kind, .unsure), subject()))
    }

    @Test func logsNeedAPlaceRoomKnowsForThem() {
        let reports = FolderSubject(name: "DiagnosticReports", path: "~/Library/Logs/DiagnosticReports", place: .logs)
        #expect(FolderCategory.mayOffer(FolderDescriber.byRules(reports), reports))
        #expect(FolderCategory.mayOffer(words(.logs), subject(place: .logs)))
        #expect(!FolderCategory.mayOffer(words(.logs), subject(place: .mapped).moved(to: "~/Work/thing")),
                "a model calling someone's folder logs is not enough")
    }

    @Test(arguments: [FolderKind.userData, .appState, .unknown])
    func yourFilesAppDataAndTheUnknownNeverAre(_ kind: FolderKind) {
        #expect(!FolderCategory.mayOffer(words(kind, .yes, certainty: .likely), subject()))
    }

    @Test func signsOfSomeonesWorkWithdrawTheOffer() {
        for mark in [FolderMark.hasGit, .hasPersonalFiles, .mostlyDocuments, .hasApps] {
            #expect(!FolderCategory.mayOffer(words(.cache, .yes), subject(marks: [mark])), "\(mark)")
        }
        #expect(FolderCategory.mayOffer(words(.cache, .yes), subject(marks: [.hasDatabase])),
                "caches keep databases of their own")
        #expect(!FolderCategory.mayOffer(words(.cache, .yes), subject(place: .mapped, marks: [.hasDatabase]).moved(to: "~/Work/thing")),
                "outside a cache place a database may be someone's data")
    }

    @Test func somethingThatWillNotComeBackIsNotOfferedExceptLogs() {
        #expect(!FolderCategory.mayOffer(words(.cache, .no), subject()))
        #expect(!FolderCategory.mayOffer(words(.models, .no), subject()))
        #expect(FolderCategory.mayOffer(words(.logs, .no), subject(place: .logs)))
    }

    @Test func modelsAreOfferedOnlyWhenTheyDownloadAgain() {
        #expect(!FolderCategory.mayOffer(words(.models, .unsure), subject("lm-studio")), "may hold imported originals")
        #expect(FolderCategory.mayOffer(words(.models, .yes), subject("huggingface")))
    }

    @Test func aFolderRoomReadOnlyPartlyIsNotOffered() {
        var partial = subject()
        partial.isPartial = true
        #expect(!FolderCategory.mayOffer(words(.cache, .yes), partial))
        #expect(!FolderCategory.mayOffer(nil, subject()))
    }
}

private extension FolderSubject {
    func moved(to path: String) -> FolderSubject {
        FolderSubject(name: name, path: path, place: place, marks: marks)
    }
}
