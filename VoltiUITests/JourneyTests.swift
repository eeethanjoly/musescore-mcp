import XCTest

/// Le parcours d'un musicien, au doigt et à la pédale, sur un iPad simulé. Chaque étape laisse une capture.
final class JourneyTests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        app = XCUIApplication()
    }

    private func launch(_ arguments: String...) {
        app.launchArguments = ["-essai", "-AppleLanguages", "(fr)", "-AppleLocale", "fr_FR"] + arguments
        app.launch()
    }

    private func shot(_ name: String) {
        let a = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private func settle(_ seconds: Double = 0.8) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private var counter: XCUIElement { app.buttons["compteur"] }

    private func openPrelude() {
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Prélude'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20), "la partition d'exemple est dans la bibliothèque")
        card.tap()
        XCTAssertTrue(counter.waitForExistence(timeout: 10))
        settle(1.2)
    }

    private func tapPage(_ x: CGFloat, _ y: CGFloat = 0.55) { app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap() }

    func test01EmptyLibrary() {
        launch()
        XCTAssertTrue(app.staticTexts["Ton pupitre est vide"].waitForExistence(timeout: 15))
        shot("01-bibliotheque-vide")
        app.buttons["exemples"].tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Prélude'")).firstMatch.waitForExistence(timeout: 20))
        settle(1.5)
        shot("02-bibliotheque")
    }

    func test02ReadAndTurn() {
        launch("-exemples")
        openPrelude()
        shot("03-lecteur")
        XCTAssertEqual(counter.label, "1 / 3")
        tapPage(0.92); settle()
        XCTAssertEqual(counter.label, "2 / 3", "toucher à droite avance")
        tapPage(0.08); settle()
        XCTAssertEqual(counter.label, "1 / 3", "toucher à gauche recule")
        app.swipeLeft(); settle()
        XCTAssertEqual(counter.label, "2 / 3", "glisser avance")
        app.swipeRight(); settle()
        XCTAssertEqual(counter.label, "1 / 3")
        // La pédale Bluetooth se présente comme un clavier.
        app.typeKey(.rightArrow, modifierFlags: []); settle()
        XCTAssertEqual(counter.label, "2 / 3", "la pédale avance")
        app.typeKey(.downArrow, modifierFlags: []); settle()
        XCTAssertEqual(counter.label, "3 / 3")
        app.typeKey(.leftArrow, modifierFlags: []); settle()
        XCTAssertEqual(counter.label, "2 / 3", "la pédale recule")
        // Coups rapprochés : aucun ne doit être perdu.
        app.typeKey(.leftArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: [])
        app.typeKey(.rightArrow, modifierFlags: []); settle()
        XCTAssertEqual(counter.label, "3 / 3", "trois coups rapides comptent tous les trois")
        tapPage(0.5); settle()
        XCTAssertFalse(counter.exists, "toucher au centre cache les commandes")
        shot("04-lecteur-plein-ecran")
        tapPage(0.5); settle()
        XCTAssertTrue(counter.exists)
        app.buttons["fermer"].tap()
        XCTAssertTrue(app.buttons["ajouter"].waitForExistence(timeout: 5))
    }

    func test03Layouts() {
        launch("-exemples")
        openPrelude()
        app.buttons["affichage"].tap()
        XCTAssertTrue(app.buttons["mode-half"].waitForExistence(timeout: 5))
        settle()
        shot("05-affichage")
        app.buttons["mode-half"].tap()
        app.buttons["OK"].firstMatch.tap(); settle()
        tapPage(0.92); settle()
        shot("06-demi-page")
        XCTAssertEqual(counter.label, "1 / 3", "la demi-page garde la page en cours en bas")
        tapPage(0.92); settle()
        XCTAssertEqual(counter.label, "2 / 3")
        XCUIDevice.shared.orientation = .landscapeLeft
        settle(2)
        shot("07-deux-pages")
        app.buttons["affichage"].tap()
        XCTAssertTrue(app.buttons["mode-scroll"].waitForExistence(timeout: 5))
        app.buttons["mode-scroll"].tap()
        app.segmentedControls.buttons["Nuit"].tap()
        app.buttons["OK"].firstMatch.tap(); settle(1.5)
        shot("08-defilement-nuit")
        app.typeKey(.downArrow, modifierFlags: []); settle(1)
        shot("09-defilement-suite")
    }

    func test04Annotate() {
        launch("-exemples")
        openPrelude()
        app.buttons["annoter"].tap()
        XCTAssertTrue(app.buttons["fin-annotation"].waitForExistence(timeout: 5))
        settle(1.5)
        shot("10-annotation-stylet")
        // Le simulateur n'a pas de stylet : on dessine au doigt.
        app.buttons["calques"].tap()
        let finger = app.buttons["Dessiner au doigt"].firstMatch
        XCTAssertTrue(finger.waitForExistence(timeout: 5))
        shot("11-calques")
        finger.tap(); settle()
        let a = app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.42)), b = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.47))
        a.press(forDuration: 0.05, thenDragTo: b); settle()
        app.buttons["outil-symbols"].tap(); settle()
        app.buttons["Nuances"].tap(); settle(0.4)
        app.buttons["forte"].tap()
        tapPage(0.62, 0.36); settle()
        app.buttons["Repères"].tap(); settle(0.4)
        app.buttons["Attention"].tap()
        tapPage(0.72, 0.52); settle(); tapPage(0.72, 0.52); settle()
        shot("12-symboles")
        app.buttons["outil-text"].tap(); settle()
        tapPage(0.35, 0.6)
        let field = app.textFields["Ton texte"]
        if field.waitForExistence(timeout: 5) {
            field.tap(); field.typeText("Respirer ici")
            app.alerts.buttons["OK"].tap()
        } else { XCTFail("la saisie de texte ne s'ouvre pas") }
        settle()
        app.buttons["outil-links"].tap(); settle()
        tapPage(0.8, 0.7)
        let target = app.buttons["Page 3"]
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        shot("13-renvoi")
        target.tap(); settle(1)
        app.buttons["fin-annotation"].tap(); settle(1.5)
        shot("14-lecture-annotee")
        settle(8)
        shot("14b-lecture-annotee-plus-tard")
        // Le renvoi saute à la page 3, puis on revient.
        app.buttons["Renvoi vers la page 3"].firstMatch.tap(); settle()
        XCTAssertEqual(counter.label, "3 / 3")
        app.buttons["Revenir au renvoi"].tap(); settle()
        XCTAssertEqual(counter.label, "1 / 3")
    }

    func test05Tools() {
        launch("-exemples")
        openPrelude()
        app.buttons["metronome"].firstMatch.tap()
        XCTAssertTrue(app.buttons["metronome-marche"].waitForExistence(timeout: 5))
        app.buttons["metronome-marche"].tap(); settle(0.7)
        shot("15-metronome")
        app.buttons["metronome-marche"].tap()
        app.buttons["OK"].firstMatch.tap(); settle()
        app.buttons["outils"].tap()
        app.buttons["Clavier et diapason"].tap(); settle(1)
        shot("16-clavier")
        app.buttons["OK"].firstMatch.tap(); settle()
        app.buttons["outils"].tap()
        app.buttons["Tourner sans les mains"].tap(); settle(1)
        shot("17-sans-les-mains")
        app.buttons["OK"].firstMatch.tap(); settle()
        app.buttons["plus"].tap()
        app.buttons["Pages, signets, ordre"].tap(); settle(1.2)
        shot("18-pages")
        app.segmentedControls.buttons["Organiser"].tap(); settle()
        shot("19-organiser")
        app.buttons["OK"].firstMatch.tap(); settle()
        app.buttons["plus"].tap()
        app.buttons["Fiche de la partition"].tap(); settle(1)
        shot("20-fiche")
    }

    func test06Setlist() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch("-exemples")
        settle(3)
        let list = app.staticTexts["Audition de décembre"].firstMatch
        XCTAssertTrue(list.waitForExistence(timeout: 20))
        list.tap()
        XCTAssertTrue(app.buttons["jouer"].waitForExistence(timeout: 5)); settle(1.2)
        shot("21-setlist")
        app.buttons["jouer"].tap()
        XCTAssertTrue(counter.waitForExistence(timeout: 10)); settle(1.2)
        shot("22-setlist-lecture")
        app.typeKey(.rightArrow, modifierFlags: []); settle(1)
        shot("23-setlist-pause")
        XCTAssertTrue(app.staticTexts["Saluer, régler le tabouret"].exists, "la pause s'affiche entre deux morceaux")
        app.typeKey(.rightArrow, modifierFlags: []); settle(1)
        XCTAssertTrue(counter.exists, "la pédale repart sur le morceau suivant")
    }

    func test07SettingsAndTransfer() {
        launch("-exemples")
        let add = app.buttons["ajouter"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 20)); settle(2)
        add.tap()
        shot("24-menu-ajouter")
        app.buttons["Depuis un ordinateur…"].tap(); settle(2.5)
        shot("25-depuis-ordinateur")
        app.buttons["Terminé"].tap(); settle()
        XCUIDevice.shared.orientation = .landscapeLeft; settle(2)
        let settings = app.buttons["Réglages"].firstMatch
        if !settings.exists { app.buttons["Afficher la barre latérale"].firstMatch.tap(); settle(1) }
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap(); settle(1)
        shot("26-reglages")
        app.descendants(matching: .any)["reglage-synchro"].firstMatch.tap(); settle(1)
        shot("27-synchronisation")
    }

    func test08FollowMusic() {
        launch("-exemples")
        openPrelude()
        app.buttons["suivre"].tap(); settle(6)
        shot("28-suivi")
        app.buttons["boucle-ligne"].tap(); settle(0.6)
        shot("29-suivi-boucle")
        app.buttons["boucle-ligne"].tap()
        // Appui long sur le dernier système : la musique y saute, puis la page tourne toute seule.
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.8)).press(forDuration: 0.9)
        let turned = expectation(for: NSPredicate(format: "label == '2 / 3'"), evaluatedWith: counter)
        wait(for: [turned], timeout: 45)
        settle(1)
        shot("30-suivi-page-tournee")
        app.buttons["fin-suivi"].tap(); settle()
        XCTAssertFalse(app.buttons["fin-suivi"].exists)
    }

    func test09RibbonAndHalf() {
        launch("-exemples")
        openPrelude()
        app.buttons["affichage"].tap(); settle(1)
        app.buttons["mode-ribbon"].tap(); settle()
        app.buttons["OK"].firstMatch.tap(); settle(3)
        shot("31-ruban")
        tapPage(0.95); settle(2)
        shot("32-ruban-suite")
        app.buttons["suivre"].tap(); settle(5)
        shot("33-ruban-suivi")
        app.buttons["fin-suivi"].tap(); settle()
        app.buttons["affichage"].tap(); settle(1)
        app.buttons["mode-half"].tap(); settle()
        app.buttons["OK"].firstMatch.tap(); settle(2)
        while !counter.label.hasPrefix("1 ") { app.typeKey(.leftArrow, modifierFlags: []); settle(0.6) }
        app.typeKey(.rightArrow, modifierFlags: []); settle(2)
        shot("34-demi-page-automatique")
    }

    func test11GuideOnPlainPDF() {
        launch("-exemples", "-sans-minutage")
        openPrelude()
        app.buttons["metronome"].firstMatch.tap(); settle(1.5)
        shot("36-metronome-suivi")
        app.swipeUp(); settle(1)
        shot("36b-metronome-mesures")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '15 mesures sur cette page'")).firstMatch.exists, "les mesures du PDF sont trouvées")
        app.buttons["OK"].firstMatch.tap(); settle()
        app.buttons["suivre-metronome"].tap(); settle(0.35)
        shot("37-decompte")
        settle(4)
        shot("38-suivi-metronome")
        let turned = expectation(for: NSPredicate(format: "label == '2 / 3'"), evaluatedWith: counter)
        wait(for: [turned], timeout: 60)
        settle(1)
        shot("39-suivi-metronome-tourne")
        app.buttons["fin-suivi-metronome"].tap(); settle()
        XCTAssertFalse(app.buttons["fin-suivi-metronome"].exists)
    }

    func test12TrashAndMerge() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch("-exemples")
        settle(3)
        let card = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Prélude'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        app.buttons["Affichage"].firstMatch.tap(); settle()
        app.buttons["Sélectionner"].tap(); settle()
        app.buttons["Toutes"].tap(); settle()
        app.buttons["Fusionner"].firstMatch.tap(); settle(1.5)
        shot("40-fusionner")
        let title = app.textFields["Titre du recueil"]
        title.tap(); title.typeText("Audition")
        app.navigationBars["Fusionner"].buttons["Fusionner"].tap()
        let merged = app.buttons.matching(NSPredicate(format: "label == 'Audition'")).firstMatch
        XCTAssertTrue(merged.waitForExistence(timeout: 15), "le recueil fusionné apparaît"); settle(1.5)
        merged.press(forDuration: 1.4)
        let remove = app.buttons["Supprimer"].firstMatch
        _ = remove.waitForExistence(timeout: 6)
        shot("40b-menu-partition")
        remove.tap(); settle(1.2)
        shot("40c-supprimer")
        XCTAssertFalse(merged.exists, "la partition quitte la bibliothèque")
        let trash = app.staticTexts["Corbeille"].firstMatch
        XCTAssertTrue(trash.waitForExistence(timeout: 5))
        trash.tap(); settle(1.5)
        shot("41-corbeille")
        app.buttons["Récupérer"].firstMatch.tap(); settle(1)
        XCTAssertTrue(app.staticTexts["La corbeille est vide"].exists)
        shot("41c-corbeille-vide")
    }

    func test13TabsStampsAndLink() {
        launch("-exemples")
        openPrelude()
        app.buttons["plus"].tap()
        app.buttons["Ouvrir une autre partition à côté…"].tap(); settle(3)
        shot("41b-choisir-onglet")
        // La bibliothèque, derrière, montre le même titre sur deux lignes : on vise celui de la liste, sur une seule.
        let titles = app.staticTexts.matching(identifier: "Menuet en sol majeur, BWV Anh. 114").allElementsBoundByIndex
        guard let row = titles.max(by: { $0.frame.width < $1.frame.width }) else { return XCTFail("le Menuet n'est pas dans la liste") }
        row.tap(); settle(1.5)
        shot("41d-onglet-choisi")
        app.navigationBars["1 choisi"].buttons["Ajouter"].tap(); settle(2)
        shot("42-onglets")
        XCTAssertTrue(app.buttons["Menuet en sol majeur, BWV Anh. 114"].exists, "la partition touchée est bien celle qui s'ouvre")
        XCTAssertEqual(app.buttons.matching(identifier: "Fermer cet onglet").count, 2)
        app.buttons["Fermer cet onglet"].firstMatch.tap(); settle()
        XCTAssertFalse(app.buttons["Fermer cet onglet"].exists)
        app.buttons["outils"].tap()
        app.buttons["Relier des iPad"].tap(); settle(1)
        app.buttons["Cet iPad dirige"].tap(); settle(1.5)
        shot("43-relier")
        if !app.buttons["Arrêter"].exists { app.swipeUp(); settle(1) }
        app.buttons["Arrêter"].firstMatch.tap(); settle()
        app.buttons["OK"].firstMatch.tap(); settle()
        app.buttons["annoter"].tap(); settle(1.5)
        app.buttons["outil-symbols"].tap(); settle()
        app.buttons["Les miens"].firstMatch.tap(); settle()
        app.buttons["dessiner-tampon"].tap(); settle(1.5)
        let sheet = app.windows.firstMatch
        let from = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.42, dy: 0.45)), to = sheet.coordinate(withNormalizedOffset: CGVector(dx: 0.58, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to); settle(3)
        shot("44-dessiner-tampon")
        app.buttons["Garder"].tap(); settle(1.5)
        tapPage(0.5, 0.5); settle(1)
        tapPage(0.2, 0.62); settle(1)
        shot("45-tampon-pose")
    }

    func test14SecondWindow() {
        launch("-exemples")
        openPrelude()
        app.buttons["plus"].tap(); settle()
        shot("46-menu-plus")
        app.buttons["Ouvrir dans une nouvelle fenêtre"].tap(); settle(4)
        shot("47-deux-fenetres")
        XCTAssertEqual(app.state, .runningForeground)
    }

    func test10Practice() {
        XCUIDevice.shared.orientation = .landscapeLeft
        launch("-exemples", "-travail")
        settle(4)
        let row = app.staticTexts["Mon travail"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap(); settle(2)
        shot("35-mon-travail")
    }
}
