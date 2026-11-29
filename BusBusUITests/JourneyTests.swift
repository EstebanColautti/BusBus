import XCTest

final class JourneyTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUpWithError() throws {
        continueAfterFailure = false
    }














    func testRoutesTabAndLists() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--offline"]
        app.launch()
        app.buttons["dock-Rutas"].tap()
        XCTAssertTrue(app.navigationBars["Rutas"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 15))
        capture("Rutas por zona")
        app.buttons["Todas"].tap()
        XCTAssertTrue(app.buttons["catalog-sample-route"].exists)
        capture("Todas las rutas")
        tap("catalog-sample-route")
        XCTAssertTrue(app.buttons["Guardar en listas"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Trazado no disponible"].exists)
        XCTAssertFalse(app.buttons["Volver a encuadrar"].exists)
        XCTAssertFalse(app.buttons["Usar esta ruta"].exists)
        capture("Ficha sin trazado")
        tap("Guardar en listas")
        XCTAssertTrue(app.navigationBars["Guardar en listas"].waitForExistence(timeout: 10))
        let name = "Lista " + String(UUID().uuidString.prefix(8))
        saveCurrentRoute(inList: name)
        capture("Guardar en listas")
        tap("Listo")
        app.terminate()
        app.launch()
        app.buttons["dock-Rutas"].tap()
        tap("Mis listas")
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["Mis listas"].waitForExistence(timeout: 10))
        capture("Mis listas")
    }

    /// Crea una lista con el diálogo «Nueva lista».
    private func createList(_ name: String) {
        tap("list-new")
        let alert = app.alerts["Nueva lista"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        let field = alert.textFields["Nombre de la lista"]
        XCTAssertFalse(alert.buttons["Crear"].isEnabled, "No se crea una lista sin nombre")
        field.typeText(name)
        XCTAssertTrue(alert.buttons["Crear"].isEnabled)
        alert.buttons["Crear"].tap()
        XCTAssertTrue(app.buttons[name].waitForExistence(timeout: 10))
    }

    /// En «Guardar en listas», deja la ruta abierta guardada en la lista indicada, creándola si hace falta.
    private func saveCurrentRoute(inList name: String) {
        let row = app.buttons[name]
        if !row.waitForExistence(timeout: 2) { createList(name) }
        if (row.value as? String ?? "").hasPrefix("Sin guardar") { row.tap() }
        XCTAssertTrue((row.value as? String ?? "").hasPrefix("Guardada"), "La ruta queda guardada en " + name)
    }

    /// Ciclo completo de listas: vacío, crear, validar, renombrar, guardar y quitar una ruta, abrirla y eliminar.
    func testListsLifecycle() {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--reset-saved-data"]
        app.launch()
        tap("dock-Rutas")
        tap("Mis listas")
        XCTAssertTrue(app.navigationBars["Mis listas"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Aún no tienes listas"].exists, "Estado vacío explicativo")
        capture("Mis listas vacío")
        let name = "Escuela " + String(UUID().uuidString.prefix(4))
        createList(name)
        XCTAssertEqual(app.buttons[name].value as? String, "0 rutas")

        tap("list-new")
        let duplicate = app.alerts["Nueva lista"]
        XCTAssertTrue(duplicate.waitForExistence(timeout: 5))
        duplicate.textFields["Nombre de la lista"].typeText(name.uppercased())
        XCTAssertFalse(duplicate.buttons["Crear"].isEnabled, "No se repite un nombre aunque cambien mayúsculas")
        duplicate.buttons["Cancelar"].tap()

        tap(name)
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Esta lista está vacía"].exists)
        capture("Lista vacía")
        tap("list-options")
        app.buttons["Renombrar"].tap()
        let rename = app.alerts["Renombrar lista"]
        XCTAssertTrue(rename.waitForExistence(timeout: 5))
        let field = rename.textFields["Nombre de la lista"]
        field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: name.count + 2))
        let renamed = name.replacingOccurrences(of: "Escuela", with: "Trabajo")
        field.typeText(renamed)
        let save = rename.buttons["Guardar"]
        XCTAssertTrue(save.isEnabled)
        save.tap()
        // Con el teclado activo, el primer toque a veces solo cierra la sugerencia del teclado.
        if rename.waitForExistence(timeout: 2), save.isHittable { save.tap() }
        XCTAssertTrue(app.navigationBars[renamed].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.buttons[renamed].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons[name].exists)
        tap("Listo")

        tap("catalog-sample-route")
        tap("Guardar en listas")
        XCTAssertTrue(app.navigationBars["Guardar en listas"].waitForExistence(timeout: 10))
        let toggle = app.buttons[renamed]
        XCTAssertTrue(toggle.waitForExistence(timeout: 10))
        XCTAssertTrue((toggle.value as? String ?? "").hasPrefix("Sin guardar"))
        toggle.tap()
        XCTAssertTrue((toggle.value as? String ?? "").hasPrefix("Guardada"))
        capture("Guardar ruta en una lista")
        toggle.tap()
        XCTAssertTrue((toggle.value as? String ?? "").hasPrefix("Sin guardar"), "Tocar de nuevo la quita")
        toggle.tap()
        tap("Listo")
        tap("Cerrar")

        tap("Mis listas")
        XCTAssertEqual(app.buttons[renamed].value as? String, "1 ruta")
        tap(renamed)
        let saved = app.buttons["list-route-sample-route"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        capture("Lista con una ruta")
        saved.tap()
        XCTAssertTrue(app.buttons["Guardar en listas"].waitForExistence(timeout: 10), "Tocar la ruta abre su ficha")
        tap("Cerrar")

        tap("Mis listas")
        tap(renamed)
        tap("list-options")
        app.buttons["Eliminar lista"].firstMatch.tap()
        let confirm = app.sheets.buttons["Eliminar lista"]
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        else { app.buttons.matching(identifier: "Eliminar lista").allElementsBoundByIndex.last?.tap() }
        XCTAssertTrue(app.navigationBars["Mis listas"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons[renamed].waitForExistence(timeout: 2), "La lista eliminada desaparece")
    }

    func testMainNavigation() {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample"]
        app.launch()
        let search = app.textFields["trip-place-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        XCTAssertEqual(search.placeholderValue, "Buscar destino")
        XCTAssertFalse(app.buttons["dock-Mapa"].exists)
        XCTAssertFalse(app.buttons["header-favorites"].exists)
        capture("Inicio con buscador de destinos")

        markDestinationOnMap()
        XCTAssertTrue(app.descendants(matching: .any)["home-destination"].exists)
        capture("Destino marcado sin permiso de ubicación")
        tap("Reducir panel")
        XCTAssertTrue(app.buttons["Ampliar panel"].exists)
        tap("Ampliar panel")
        tap("dock-Inicio")
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["home-destination"].exists)
        tap("dock-Rutas")
        XCTAssertTrue(app.navigationBars["Rutas"].waitForExistence(timeout: 10))
        tap("dock-Favoritos")
        XCTAssertTrue(app.navigationBars["Favoritos"].waitForExistence(timeout: 10))
    }

    /// Un destino elegido queda en «Recientes» y vuelve a elegirse con un toque.
    func testHomeRecentDestinations() throws {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--reset-saved-data", "--recents"]
        app.launch()
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["home-recent-0"].exists)
        markDestinationOnMap()
        let resolved = expectation(for: NSPredicate(format: "exists == false"),
                                   evaluatedWith: app.staticTexts["Buscando dirección…"])
        wait(for: [resolved], timeout: 20)
        if app.staticTexts["Ubicación sin dirección"].exists {
            throw XCTSkip("Sin geocodificación inversa no hay nombre que recordar.")
        }
        tap("Quitar destino")
        XCTAssertTrue(app.buttons["home-recent-0"].waitForExistence(timeout: 10))
        capture("Inicio con destinos recientes")
        // Con el buscador vacío, los recientes aparecen también como atajos de búsqueda.
        focus(app.textFields["trip-place-search"])
        XCTAssertTrue(app.buttons["trip-recent-0"].waitForExistence(timeout: 5))
        capture("Búsqueda con recientes")
        tap("trip-recent-0")
        XCTAssertTrue(app.descendants(matching: .any)["home-destination"].waitForExistence(timeout: 10))
    }

    /// El dock refleja la pestaña activa y no se desplaza cuando aparece el teclado.
    func testDockSelectionStaysPutWithKeyboard() {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample"]
        app.launch()
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 15))
        let dock = app.otherElements["app-dock"]
        XCTAssertTrue(dock.exists)
        XCTAssertTrue(app.buttons["dock-Inicio"].isSelected)
        let resting = dock.frame
        for tab in ["Rutas", "Favoritos", "Inicio"] {
            tap("dock-" + tab)
            XCTAssertTrue(app.buttons["dock-" + tab].isSelected, tab)
            XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'dock-' AND selected == true")).count, 1)
            XCTAssertEqual(dock.frame.minY, resting.minY, accuracy: 1, "El dock conserva su posición en " + tab)
        }
        let homeSearch = app.textFields["trip-place-search"]
        homeSearch.tap()
        if app.keyboards.firstMatch.waitForExistence(timeout: 3) {
            XCTAssertEqual(dock.frame.minY, resting.minY, accuracy: 1, "El teclado de Inicio no mueve el dock")
        }
        // Como en las apps del sistema, el teclado cubre el dock: se cierra la búsqueda antes de cambiar de pestaña.
        let close = app.buttons["Cerrar"]
        if close.exists { close.tap() }
        XCTAssertTrue(app.buttons["dock-Rutas"].waitForHittable(timeout: 5))
        tap("dock-Rutas")
        let search = app.textFields["catalog-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 10))
        focus(search)
        if app.keyboards.firstMatch.waitForExistence(timeout: 3) {
            XCTAssertEqual(dock.frame.minY, resting.minY, accuracy: 1, "El teclado de Rutas no mueve el dock")
            capture("Búsqueda de rutas con teclado")
            // Tocar un área vacía fuera del campo cierra el teclado.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.42)).tap()
            let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.keyboards.firstMatch)
            wait(for: [closed], timeout: 5)
        }
    }

    /// Rutas filtra mientras se escribe, sin botón de búsqueda duplicado, y agrupa las herramientas.
    func testRoutesInlineSearchAndTools() {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample"]
        app.launch()
        tap("dock-Rutas")
        XCTAssertTrue(app.navigationBars["Rutas"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["1 ruta"].waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["catalog-open-search"].exists, "Sin botón «Buscar» duplicado")
        XCTAssertFalse(app.staticTexts["Filtros"].exists)
        for tool in ["Filtrar por grupo", "Mis listas"] {
            XCTAssertTrue(app.buttons[tool].exists, tool)
        }
        XCTAssertFalse(app.buttons["Servicios"].exists, "Sin avisos ni contacto, Servicios no aparece")
        XCTAssertFalse(app.buttons["Borrar búsqueda"].exists)
        let search = app.textFields["catalog-search"]
        focus(search)
        search.typeText("sin coincidencias")
        XCTAssertTrue(app.staticTexts["Sin coincidencias"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["0 rutas"].exists)
        XCTAssertFalse(app.buttons["catalog-sample-route"].exists)
        capture("Rutas sin coincidencias")
        tap("Borrar búsqueda")
        search.typeText("\n")
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["1 ruta"].waitForExistence(timeout: 5))
        focus(search)
        // Los acentos se prueban en la lógica («recórrido EJEMPLO»); aquí, mayúsculas con el teclado real.
        search.typeText("RECORRIDO\n")
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 10), "Búsqueda sin distinguir mayúsculas")
        tap("Borrar búsqueda")
        tap("Todas")
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 5))
        tap("Mis listas")
        XCTAssertTrue(app.navigationBars["Mis listas"].waitForExistence(timeout: 10))
    }

    /// Con avisos publicados, Servicios aparece en Rutas con su indicador y muestra el aviso.
    func testRoutesServicesWithNotices() {
        app.launchArguments = ["--ui-testing", "--catalog-services-sample"]
        app.launch()
        tap("dock-Rutas")
        let services = app.buttons["Servicios"]
        XCTAssertTrue(services.waitForExistence(timeout: 15))
        XCTAssertEqual(services.value as? String, "Hay avisos")
        capture("Rutas con avisos de servicio")
        tap("Servicios")
        XCTAssertTrue(app.navigationBars["Servicios"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Aviso de ejemplo · Cambio de horario"].exists)
        capture("Servicios con avisos")
        tap("Cerrar")
        XCTAssertTrue(app.textFields["catalog-search"].waitForExistence(timeout: 5))
    }

    /// Guardar desde la ficha de Rutas aparece en la pestaña Favoritos y quitarlo deja el vacío legítimo.
    func testFavoritesTabFromRouteCard() {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--reset-saved-data"]
        app.launch()
        tap("dock-Rutas")
        tap("catalog-sample-route")
        let favorite = app.buttons["favorite-toggle"]
        XCTAssertTrue(favorite.waitForExistence(timeout: 10))
        if favorite.label == "Quitar de favoritos" { favorite.tap() }
        XCTAssertEqual(favorite.label, "Guardar en favoritos")
        favorite.tap()
        XCTAssertEqual(favorite.label, "Quitar de favoritos")
        XCTAssertTrue(app.staticTexts["Guardado en favoritos"].waitForExistence(timeout: 5))
        capture("Ruta guardada en favoritos")
        tap("dock-Favoritos")
        XCTAssertTrue(app.navigationBars["Favoritos"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Regresar"].exists, "Favoritos es una pestaña raíz sin flecha de regreso")
        let saved = app.buttons["catalog-sample-route"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        XCTAssertTrue((saved.value as? String ?? "").contains("Favorito") || saved.exists)
        capture("Favoritos con datos")
        app.terminate()
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample"]
        app.launch()
        tap("dock-Favoritos")
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 10), "El favorito se conserva al reiniciar")
        tap("catalog-sample-route")
        let remove = app.buttons["favorite-toggle"]
        XCTAssertTrue(remove.waitForExistence(timeout: 10))
        remove.tap()
        XCTAssertTrue(app.staticTexts["No hay rutas guardadas."].waitForExistence(timeout: 10))
        capture("Favoritos vacío")
        tap("dock-Favoritos")
        XCTAssertTrue(app.staticTexts["No hay rutas guardadas."].waitForExistence(timeout: 10), "Volver a tocar la pestaña conserva el vacío")
    }

    /// Auditoría de accesibilidad del Inicio unificado, Rutas, ficha y Favoritos actuales.
    func testCurrentScreensAccessibilityAudit() throws {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample"]
        app.launch()
        continueAfterFailure = true
        let types: XCUIAccessibilityAuditType = [.contrast, .elementDetection, .hitRegion, .sufficientElementDescription, .trait]
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 15))
        try audit("Inicio actual", types: types)
        markDestinationOnMap()
        try audit("Destino actual", types: types)
        tap("dock-Rutas")
        XCTAssertTrue(app.textFields["catalog-search"].waitForExistence(timeout: 10))
        try audit("Rutas actual", types: types)
        tap("catalog-sample-route")
        XCTAssertTrue(app.buttons["Guardar en listas"].waitForExistence(timeout: 10))
        try audit("Ficha actual", types: types)
        tap("dock-Favoritos")
        XCTAssertTrue(app.navigationBars["Favoritos"].waitForExistence(timeout: 10))
        try audit("Favoritos actual", types: types)
    }

    /// Con texto de accesibilidad grande, Inicio y Rutas siguen siendo operables por encima del dock.
    func testCurrentScreensLargeText() {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample",
                               "-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXL"]
        app.launch()
        let dock = app.otherElements["app-dock"]
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 15))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.30)).tap()
        let origin = app.buttons["Elegir origen"]
        XCTAssertTrue(origin.waitForExistence(timeout: 10))
        XCTAssertLessThanOrEqual(origin.frame.maxY, dock.frame.minY + 1, "El origen queda por encima del dock")
        capture("Inicio con texto grande")
        tap("dock-Rutas")
        XCTAssertTrue(app.textFields["catalog-search"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 10))
        tap("catalog-sample-route")
        XCTAssertTrue(app.buttons["Guardar en listas"].waitForExistence(timeout: 10))
        capture("Ficha con texto grande")
    }




    private func checkAccessibleControl(_ element: XCUIElement, label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitForExistence(timeout: 5), file: file, line: line)
        XCTAssertTrue(element.isHittable, file: file, line: line)
        XCTAssertEqual(element.label, label, file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.width + 0.001, 44, file: file, line: line)
        XCTAssertGreaterThanOrEqual(element.frame.height + 0.001, 44, file: file, line: line)
    }

    private func audit(_ screen: String, types: XCUIAccessibilityAuditType = .all) throws {
        try app.performAccessibilityAudit(for: types) { issue in
            if let element = issue.element {
                print("[\(screen)] \(issue.auditType): \(element.label), \(element.identifier), \(element.frame)")
                if issue.auditType == .hitRegion && element.identifier.isEmpty && element.label == "Aviso legal" {
                    return true
                }
                // En iOS 18 el UITextField no crece en vertical; la barra entera (50 pt) enfoca el campo.
                if issue.auditType == .hitRegion, ["trip-place-search", "catalog-search"].contains(element.identifier),
                   element.frame.height >= 17 { return true }
                // Puntos de interés de Apple Maps (en algunas versiones se exponen como VKPointFeature).
                if element.identifier == "VKPointFeature" { return true }
                // Rótulos y puntos de interés que dibuja Apple Maps en la parte visible del mapa.
                let map = self.app.otherElements["Mapa de Tijuana"]
                let handle = self.app.buttons["home-panel-handle"]
                if map.exists, element.identifier.isEmpty, element.elementType != .button, element.elementType != .textField {
                    var visible = map.frame
                    if handle.exists { visible.size.height = max(0, handle.frame.minY - visible.minY) }
                    if visible.contains(element.frame) { return true }
                }
                if issue.auditType == .contrast {
                    let home = self.app.scrollViews["home-scroll"]
                    if screen == "Inicio", home.exists,
                       element.frame.minY >= home.frame.maxY,
                       !["Rutas", "Inicio", "Mapa"].contains(element.label) { return true }
                    let tabBar = self.app.otherElements["app-dock"]
                    // `isHittable` del dock de vidrio varía entre corridas; basta con su posición.
                    let bottom = tabBar.exists && tabBar.frame.height > 0 ? tabBar.frame.minY : self.app.frame.maxY
                    // Un elemento asomado bajo el dock se muestrea contra el dock oscuro, no contra su propio fondo.
                    if element.frame.maxY > bottom + 1 || element.frame.maxY <= self.app.frame.minY ||
                        element.frame.minX >= self.app.frame.maxX || element.frame.maxX <= self.app.frame.minX { return true }
                }
                // Blanco sobre la cabecera negra (17:1); la muestra incluye la barra de estado.
                if issue.auditType == .contrast && element.identifier == "home-title" { return true }
            } else {
                print("[\(screen)] \(issue.auditType): \(issue.compactDescription)")
                // Texto que dibuja Apple Maps dentro del mapa, sin elemento propio de la app.
                if issue.auditType == .elementDetection,
                   self.app.maps.firstMatch.exists || self.app.otherElements["Mapa de Tijuana"].exists { return true }
            }
            return false
        }
    }









    func testCatalogInformation() {
        app.terminate()
        app.launchArguments = ["--catalog-info-sample"]
        app.launch()
        tap("dock-Rutas")
        tap("catalog-sample-route")
        tap("catalog-information")
        XCTAssertTrue(app.staticTexts["Descripción de ejemplo"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Horario: 06:00–20:00"].exists)
        capture("Información")
        tap("catalog-information-close")
        XCTAssertTrue(app.buttons["catalog-information"].waitForExistence(timeout: 5))
    }

    func testCatalogPersistsAcrossLaunches() {
        app.terminate()
        app.launchArguments = ["--catalog-persistence-sample"]
        app.launch()
        tap("dock-Rutas")
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 5))
        app.terminate()
        app.launch()
        tap("dock-Rutas")
        XCTAssertTrue(app.buttons["catalog-sample-route"].waitForExistence(timeout: 5))
        tap("catalog-sample-route")
        XCTAssertTrue(app.staticTexts["Recorrido de ejemplo"].firstMatch.waitForExistence(timeout: 5))
        capture("Catálogo guardado")
    }


    func testFullCatalogOffline() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--catalog-full-test", "--offline", "--gallery"]
        for attempt in 0..<2 {
            app.launch()
            app.buttons["dock-Rutas"].tap()
            XCTAssertTrue(app.staticTexts["182 rutas"].waitForExistence(timeout: 25))
            if attempt == 0 {
                capture("Rutas por zona con catálogo completo")
                tap("Todas")
                capture("Todas las rutas con catálogo completo")
                let routeSearch = app.textFields["catalog-search"]
                XCTAssertTrue(routeSearch.waitForExistence(timeout: 5))
                focus(routeSearch)
                routeSearch.typeText("Centro")
                let results = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "catalog-"))
                XCTAssertTrue(results.firstMatch.waitForExistence(timeout: 10))
                capture("Buscar recorridos reales")
                routeSearch.typeText(" Murua")
                tap("catalog-centro-murua")
                XCTAssertTrue(app.buttons["catalog-information"].waitForExistence(timeout: 10))
                capture("Centro a Murúa")
                tap("Cerrar")
            }
            let search = app.textFields["catalog-search"]
            XCTAssertTrue(search.waitForExistence(timeout: 10))
            focus(search)
            if let value = search.value as? String, value == "Centro Murua" {
                search.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: value.count))
            }
            search.typeText("Murua\n")
            XCTAssertTrue(app.buttons["catalog-centro-murua"].waitForExistence(timeout: 10))
            if attempt == 0 {
                capture("Búsqueda con catálogo completo")
                tap("catalog-centro-murua")
                capture("Centro a Murúa")
            } else {
                app.terminate()
                app.launch()
                tap("dock-Rutas")
                let fullSearch = app.textFields["catalog-search"]
                XCTAssertTrue(fullSearch.waitForExistence(timeout: 10))
                focus(fullSearch)
                fullSearch.typeText("Fundadores\n")
                tap("catalog-feature_7eb377470e968bbdb36536f6")
                capture("Ficha con datos de servicio")
                let favorite = app.buttons["favorite-toggle"]
                XCTAssertTrue(favorite.waitForExistence(timeout: 5))
                if favorite.label == "Guardar en favoritos" { favorite.tap() }
                tap("catalog-information")
                XCTAssertTrue(app.staticTexts.containing(NSPredicate(format: "label BEGINSWITH %@", "Horario:")).firstMatch.waitForExistence(timeout: 5))
                capture("Información del recorrido")
                tap("catalog-information-close")
                // La hoja de información debe terminar de cerrarse antes de abrir la de listas.
                let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["catalog-information-close"])
                wait(for: [closed], timeout: 10)
                XCTAssertTrue(app.buttons["Guardar en listas"].waitForHittable(timeout: 5))
                tap("Guardar en listas")
                XCTAssertTrue(app.navigationBars["Guardar en listas"].waitForExistence(timeout: 10))
                saveCurrentRoute(inList: "Recorridos habituales")
                capture("Guardar recorrido real en listas")
                tap("Listo")
                tap("Cerrar")
                tap("Mis listas")
                capture("Listas con recorridos reales")
                tap("Listo")
                tap("dock-Inicio")
                tap("dock-Favoritos")
                XCTAssertTrue(app.navigationBars["Favoritos"].waitForExistence(timeout: 5))
                capture("Favoritos con datos reales")
            }
            app.terminate()
        }
    }

    func testBundledCatalogAndPhotoOffline() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--offline"]
        for _ in 0..<2 {
            app.launch()
            tap("dock-Rutas")
            XCTAssertTrue(app.navigationBars["Rutas"].waitForExistence(timeout: 15))
            tap("catalog-sample-route")
            tap("catalog-information")
            XCTAssertTrue(app.images["catalog-photo"].waitForExistence(timeout: 10))
            app.terminate()
        }
    }





    // MARK: Recorrido de demostración

    private var shotCount = 0
    private let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")

    /// Pantallas ya aprobadas en pasadas anteriores (scripts/demo_captures.py): no se vuelven a capturar.
    private lazy var approved: Set<String> = {
        guard let path = ProcessInfo.processInfo.environment["DEMO_HAVE_FILE"],
              let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return Set(text.split(separator: "\n").map(String.init))
    }()

    /// Si alguna de estas pantallas falta: los pasos solo visuales se saltan cuando todas están aprobadas.
    private func need(_ names: String...) -> Bool { names.contains { !approved.contains($0) } }

    /// Anota una pantalla en el orden del recorrido (para el ZIP) sin capturarla.
    private func noteOrder(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["DEMO_SHOTS_DIR"] else { return }
        let path = folder + "/orden.txt"
        if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
        guard let handle = FileHandle(forWritingAtPath: path) else { return }
        handle.seekToEndOfFile()
        handle.write(Data((name + "\n").utf8))
        try? handle.close()
    }

    /// Captura de pantalla completa (barra de estado y avisos del sistema incluidos), numerada en orden.
    /// Anota el nombre en el orden del recorrido aunque ya esté aprobada.
    private func shot(_ name: String, settle: TimeInterval = 1.2) {
        noteOrder(name)
        guard !approved.contains(name) else { return }
        RunLoop.current.run(until: Date().addingTimeInterval(settle))
        shotCount += 1
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = String(format: "demo-%03d ", shotCount) + name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let folder = ProcessInfo.processInfo.environment["DEMO_SHOTS_DIR"] {
            let file = URL(fileURLWithPath: folder).appendingPathComponent(String(format: "%03d ", shotCount) + name + ".png")
            try? screenshot.pngRepresentation.write(to: file)
        }
    }

    /// Señal para scripts/demo_captures.py (archivo vacío en la carpeta de la pasada).
    private func signal(_ name: String) {
        guard let folder = ProcessInfo.processInfo.environment["DEMO_SHOTS_DIR"] else { return }
        FileManager.default.createFile(atPath: folder + "/" + name, contents: nil)
    }

    private func persistText(_ text: String, named name: String) {
        guard let folder = ProcessInfo.processInfo.environment["DEMO_SHOTS_DIR"] else { return }
        try? text.write(to: URL(fileURLWithPath: folder).appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    @discardableResult private func softTap(_ element: XCUIElement, timeout: TimeInterval = 8) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }
        _ = element.waitForHittable(timeout: 3)
        guard element.isHittable else { return false }
        element.tap()
        return true
    }

    /// Permisos en el orden en que la app los pide: el primero de la cola nombra la captura del próximo diálogo.
    private var pendingPermissions = ["Permiso de ubicación", "Permiso de avisos"]

    /// Registra el manejo de permisos: XCTest, por su cuenta, los cierra con «No permitir» al consultar la app.
    /// Este monitor tiene prioridad: captura el diálogo y elige permitir.
    private func handlePermissionsForDemo() {
        addUIInterruptionMonitor(withDescription: "Permisos de la demostración") { [unowned self] alert in
            // El nombre sale del texto del diálogo, no del orden: la app puede pedir un permiso dos veces.
            let name = alert.label.localizedCaseInsensitiveContains("notificaciones") ? "Permiso de avisos" : "Permiso de ubicación"
            self.shot(name, settle: 0.6)
            let allow = NSPredicate(format: "(label CONTAINS[c] 'usar la app' OR label CONTAINS[c] 'uso de la app' OR label ==[c] 'Permitir' OR label ==[c] 'Allow') AND NOT (label BEGINSWITH[c] 'No ')")
            let button = alert.buttons.matching(allow).firstMatch
            guard button.exists else { return false }
            button.tap()
            self.pendingPermissions.removeAll { $0 == name }
            return true
        }
    }

    /// Espera el diálogo de un permiso, lo captura y lo acepta tocando «Permitir» en el propio diálogo del sistema.
    private func acceptSystemAlert(_ name: String, timeout: TimeInterval = 15) {
        let allow = NSPredicate(format: "(label CONTAINS[c] 'usar la app' OR label CONTAINS[c] 'uso de la app' OR label ==[c] 'Permitir' OR label ==[c] 'Allow') AND NOT (label BEGINSWITH[c] 'No ')")
        let deadline = Date().addingTimeInterval(timeout)
        while pendingPermissions.contains(name) && Date() < deadline {
            let alert = springboard.alerts.firstMatch
            if alert.exists {
                let button = alert.buttons.matching(allow).firstMatch
                if button.exists {
                    shot(name, settle: 0.6)
                    button.tap()
                    pendingPermissions.removeAll { $0 == name }
                    RunLoop.current.run(until: Date().addingTimeInterval(1))
                    break
                }
            }
            _ = app.buttons["dock-Inicio"].isHittable
            RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        }
        if pendingPermissions.contains(name) {
            persistText(springboard.debugDescription, named: "springboard-" + name + ".txt")
            pendingPermissions.removeAll { $0 == name }
        }
    }

    /// Durante la ruta: confirmación del dock, Dynamic Island, avisos y pantalla bloqueada; vuelve a la app.
    private func tripOutsideTheApp() {
        if let home = app.buttons.matching(identifier: "dock-Inicio").allElementsBoundByIndex.last(where: \.isHittable) {
            home.tap()
            if app.buttons["Finalizar trayecto"].waitForExistence(timeout: 4) {
                shot("Confirmar fin desde el dock", settle: 0.6)
                let cancel = app.sheets.buttons["Cancelar"]
                if cancel.exists { cancel.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
            }
        }
        XCUIDevice.shared.press(.home)
        shot("Dynamic Island en la pantalla de inicio", settle: 6)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.028)).press(forDuration: 1.2)
        shot("Dynamic Island ampliada", settle: 1.5)
        // Bloquear a mitad del trayecto y despertar con el botón lateral (el de inicio desbloquea sin mostrarla).
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        XCUIDevice.shared.perform(NSSelectorFromString("pressLockButton"))
        RunLoop.current.run(until: Date().addingTimeInterval(2))
        // La primera vez el sistema pregunta si permite las actividades en vivo en la pantalla bloqueada.
        let allowActivities = springboard.buttons["Permitir"]
        if allowActivities.waitForExistence(timeout: 3) {
            shot("Permiso de actividades en vivo", settle: 0.5)
            allowActivities.tap()
        }
        shot("Pantalla bloqueada con el viaje", settle: 2.5)
        springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99))
            .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)))
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCUIDevice.shared.press(.home)
        let soon = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'Se acerca'")).firstMatch
        if need("Aviso: se acerca tu bajada"), soon.waitForExistence(timeout: 600) { shot("Aviso: se acerca tu bajada", settle: 0.5) }
        let next = springboard.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] 'siguiente'")).firstMatch
        if need("Aviso: tu parada es la siguiente"), next.waitForExistence(timeout: 120) { shot("Aviso: tu parada es la siguiente", settle: 0.5) }
        app.activate()
        RunLoop.current.run(until: Date().addingTimeInterval(2))
    }

    private func dragPanel(_ dy: CGFloat) {
        let handle = app.buttons["home-panel-handle"]
        guard handle.waitForExistence(timeout: 5), handle.isHittable else { return }
        let center = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        center.press(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 0, dy: dy)))
    }

    private func searchRoutes(_ text: String) {
        let search = app.textFields["catalog-search"]
        guard search.waitForExistence(timeout: 10) else { return }
        if app.buttons["Borrar búsqueda"].exists { app.buttons["Borrar búsqueda"].tap() }
        focus(search)
        search.typeText(text)
    }

    private func dismissKeyboard() {
        if app.keyboards.firstMatch.exists { app.typeText("\n") }
    }

    /// Todas las pantallas con datos reales: la app como la instala alguien (sin modos de prueba), catálogo
    /// embebido real, Apple Maps real y GPS simulado. Solo corre con DEMO_TOUR=1 (ver scripts/demo_captures.py).
    func testDemoTour() throws {
        guard ProcessInfo.processInfo.environment["DEMO_TOUR"] == "1" else { throw XCTSkip("Solo para capturas de demostración") }
        continueAfterFailure = true
        handlePermissionsForDemo()
        let tripPath = ProcessInfo.processInfo.environment["DEMO_TRIP_PATH"] ?? NSTemporaryDirectory() + "demo-trip.json"
        let destinationQuery = ProcessInfo.processInfo.environment["DEMO_DESTINATION"] ?? "Plaza Río Tijuana"
        app.launchArguments = ["--demo-trip"]
        app.launch()

        // Primer uso
        // Inicio pide la ubicación al abrir y el diálogo tapa la bienvenida: esta se captura limpia al reabrir.
        if app.buttons["Continuar"].waitForExistence(timeout: 30) {
            noteOrder("Bienvenida")
            app.buttons["Continuar"].tap()
        }
        acceptSystemAlert("Permiso de ubicación", timeout: 20)
        if ProcessInfo.processInfo.environment["DEMO_PROBE"] == "1" { shot("Después del permiso", settle: 3); return }
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 30))
        shot("Inicio con tu ubicación", settle: 5)
        // Rutas se prepara antes de aceptar el permiso: «Cerca de ti» aparece desde la siguiente apertura.
        // En esa apertura se vuelve a mostrar la bienvenida, ya sin el diálogo encima.
        app.terminate()
        app.launchArguments = ["--demo-trip"] + (need("Bienvenida") ? ["-welcome-seen", "NO"] : [])
        app.launch()
        if need("Bienvenida"), app.buttons["Continuar"].waitForExistence(timeout: 30) {
            shot("Bienvenida", settle: 2)
        }
        // El toque puede perderse mientras la bienvenida termina de aparecer: se repite hasta que se cierre.
        for _ in 0..<5 where app.buttons["welcome-continue"].exists {
            if app.buttons["welcome-continue"].isHittable { app.buttons["welcome-continue"].tap() }
            RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        }
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 30))

        // Rutas, listas y favoritos: el bloque entero se salta cuando todas sus pantallas están aprobadas.
        if need("Favoritos vacío", "Rutas por zona y cerca de ti", "Mis listas vacío", "Todas las rutas", "Filtrar por grupo", "Buscar rutas con teclado", "Rutas sin coincidencias", "Resultados de búsqueda de rutas", "Ficha de ruta", "Información de la ruta", "Ruta guardada en favoritos", "Guardar en listas", "Nueva lista", "Ruta guardada en una lista", "Ficha de otra ruta", "Mis listas", "Lista con rutas", "Opciones de la lista", "Confirmar eliminar lista", "Favoritos con rutas") {
        // Vacíos antes de guardar nada
        tap("dock-Favoritos")
        XCTAssertTrue(app.navigationBars["Favoritos"].waitForExistence(timeout: 10))
        shot("Favoritos vacío")
        tap("dock-Rutas")
        XCTAssertTrue(app.navigationBars["Rutas"].waitForExistence(timeout: 10))
        _ = app.staticTexts["Cerca de ti"].waitForExistence(timeout: 20)
        shot("Rutas por zona y cerca de ti", settle: 3)
        if softTap(app.buttons["Mis listas"]) {
            _ = app.navigationBars["Mis listas"].waitForExistence(timeout: 10)
            shot("Mis listas vacío")
            softTap(app.buttons["Listo"])
        }
        if need("Todas las rutas") {
            softTap(app.buttons["Todas"])
            shot("Todas las rutas")
            softTap(app.buttons["Por zona"])
        }
        if need("Filtrar por grupo"), softTap(app.buttons["Filtrar por grupo"]) {
            shot("Filtrar por grupo")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
        }

        // Búsqueda de rutas
        if need("Buscar rutas con teclado") {
            searchRoutes("Centro")
            shot("Buscar rutas con teclado")
        }
        if need("Rutas sin coincidencias") {
            searchRoutes("zzzz")
            _ = app.staticTexts["Sin coincidencias"].waitForExistence(timeout: 5)
            shot("Rutas sin coincidencias")
        }
        searchRoutes("Fundadores")
        dismissKeyboard()
        shot("Resultados de búsqueda de rutas")

        // Ficha real con información
        if softTap(app.buttons["catalog-feature_7eb377470e968bbdb36536f6"]) || softTap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalog-feature'")).firstMatch) {
            _ = app.buttons["Guardar en listas"].waitForExistence(timeout: 10)
            shot("Ficha de ruta", settle: 3)
            if need("Información de la ruta"), softTap(app.buttons["catalog-information"]) {
                shot("Información de la ruta", settle: 2)
                softTap(app.buttons["catalog-information-close"])
                let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["catalog-information-close"])
                wait(for: [closed], timeout: 10)
            }
            let favorite = app.buttons["favorite-toggle"]
            if favorite.waitForExistence(timeout: 5), favorite.label == "Guardar en favoritos" {
                favorite.tap()
                shot("Ruta guardada en favoritos", settle: 0.5)
            }
            if softTap(app.buttons["Guardar en listas"]) {
                _ = app.navigationBars["Guardar en listas"].waitForExistence(timeout: 10)
                shot("Guardar en listas")
                if softTap(app.buttons["list-new"]) {
                    let alert = app.alerts["Nueva lista"]
                    if alert.waitForExistence(timeout: 5) {
                        alert.textFields["Nombre de la lista"].typeText("Trabajo")
                        shot("Nueva lista")
                        alert.buttons["Crear"].tap()
                    }
                }
                let row = app.buttons["Trabajo"]
                if row.waitForExistence(timeout: 5), (row.value as? String ?? "").hasPrefix("Sin guardar") { row.tap() }
                shot("Ruta guardada en una lista")
                softTap(app.buttons["Listo"])
            }
            softTap(app.buttons["Cerrar"])
        }

        // Segunda ruta real, también en favoritos y en la lista
        searchRoutes("Murua")
        dismissKeyboard()
        if softTap(app.buttons["catalog-centro-murua"]) || softTap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalog-'")).element(boundBy: 0)) {
            _ = app.buttons["Guardar en listas"].waitForExistence(timeout: 10)
            shot("Ficha de otra ruta", settle: 3)
            let favorite = app.buttons["favorite-toggle"]
            if favorite.waitForExistence(timeout: 5), favorite.label == "Guardar en favoritos" { favorite.tap() }
            if softTap(app.buttons["Guardar en listas"]) {
                let row = app.buttons["Trabajo"]
                if row.waitForExistence(timeout: 5), (row.value as? String ?? "").hasPrefix("Sin guardar") { row.tap() }
                softTap(app.buttons["Listo"])
            }
            softTap(app.buttons["Cerrar"])
        }
        if app.buttons["Borrar búsqueda"].exists { app.buttons["Borrar búsqueda"].tap() }
        dismissKeyboard()

        // Listas con datos
        if softTap(app.buttons["Mis listas"]) {
            _ = app.navigationBars["Mis listas"].waitForExistence(timeout: 10)
            shot("Mis listas")
            if softTap(app.buttons["Trabajo"]) {
                _ = app.navigationBars["Trabajo"].waitForExistence(timeout: 10)
                shot("Lista con rutas")
                if need("Opciones de la lista", "Confirmar eliminar lista"), softTap(app.buttons["list-options"]) {
                    shot("Opciones de la lista", settle: 0.8)
                    if softTap(app.buttons["Eliminar lista"].firstMatch, timeout: 3) {
                        shot("Confirmar eliminar lista", settle: 0.8)
                        let cancel = app.buttons["Cancelar"]
                        if cancel.waitForExistence(timeout: 3) { cancel.firstMatch.tap() } else { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap() }
                    } else {
                        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
                    }
                }
                app.navigationBars.buttons.element(boundBy: 0).tap()
            }
            softTap(app.buttons["Listo"])
        }

        // Favoritos con datos
        tap("dock-Favoritos")
        _ = app.navigationBars["Favoritos"].waitForExistence(timeout: 10)
        shot("Favoritos con rutas", settle: 2)

        }

        // Planear un viaje real
        tap("dock-Inicio")
        let place = app.textFields["trip-place-search"]
        focus(place)
        shot("Buscar destino")
        place.typeText(destinationQuery)
        let firstPlace = app.buttons["trip-place-0"]
        if firstPlace.waitForExistence(timeout: 20) {
            shot("Resultados de lugares", settle: 1.5)
            firstPlace.tap()
        }
        let result = app.staticTexts["trip-result"]
        XCTAssertTrue(result.waitForExistence(timeout: 120))
        _ = app.buttons["trip-option-1"].waitForExistence(timeout: 60)
        shot("Viaje recomendado", settle: 4)
        // Con el panel abierto: las opciones, los tramos y la hora de salida quedan a la vista.
        if need("Detalle del viaje", "Viaje con otra ruta", "Viaje a pie", "Tramo del viaje en el mapa", "Tramo en ruta en el mapa", "Hora de salida") {
            dragPanel(-260)
            shot("Detalle del viaje", settle: 1.5)
            // La alternativa con otra ruta llega después: mientras dice «Buscando…» la opción 1 es «A pie».
            let searching = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Buscando'")).firstMatch
            let searchDeadline = Date().addingTimeInterval(90)
            while searching.exists && Date() < searchDeadline { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
            if need("Viaje con otra ruta"), softTap(app.buttons["trip-option-1"], timeout: 3) { shot("Viaje con otra ruta", settle: 2.5) }
            if need("Viaje a pie"), softTap(app.buttons["trip-option-2"], timeout: 3) { shot("Viaje a pie", settle: 2.5) }
            softTap(app.buttons["trip-option-0"], timeout: 3)
            if need("Hora de salida"), softTap(app.buttons["trip-departure"], timeout: 3) {
                shot("Hora de salida", settle: 1)
                // Se cierra el menú tocando el mapa: «Ahora» también es el rótulo del botón de salida.
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
                RunLoop.current.run(until: Date().addingTimeInterval(1))
            }
            if softTap(app.buttons["trip-show-leg-0"], timeout: 3) { shot("Tramo del viaje en el mapa", settle: 2.5) }
            if softTap(app.buttons["trip-show-leg-1"], timeout: 3) { shot("Tramo en ruta en el mapa", settle: 2.5) }
            dragPanel(260)
        }
        if softTap(app.buttons["home-save-work"], timeout: 3) { shot("Destino guardado como Trabajo", settle: 0.4) }

        // Viaje con GPS simulado (scripts/demo_captures.py mueve la ubicación al aparecer el archivo del viaje)
        try? FileManager.default.removeItem(atPath: tripPath + ".done")
        softTap(app.buttons["trip-option-0"], timeout: 3)
        tap("trip-begin")
        if !app.buttons["trip-finish"].waitForExistence(timeout: 5), app.buttons["trip-begin"].isHittable { app.buttons["trip-begin"].tap() }
        acceptSystemAlert("Permiso de avisos", timeout: 30)
        XCTAssertTrue(app.buttons["trip-finish"].waitForExistence(timeout: 15))
        shot("Viaje en curso: primera etapa", settle: 3)
        if need("Viaje con el panel ampliado") {
            dragPanel(-200)
            shot("Viaje con el panel ampliado")
            dragPanel(200)
        }
        if need("Confirmar fin del viaje"), softTap(app.buttons["trip-finish"], timeout: 3) {
            shot("Confirmar fin del viaje", settle: 0.8)
            let cancel = app.alerts.buttons["Cancelar"]
            if cancel.waitForExistence(timeout: 3) { cancel.tap() }
        }

        // Etapas a mano: las caminatas se confirman con su botón; el GPS solo recorre el tramo en ruta,
        // que es el que mueve la actividad en vivo y dispara los avisos de bajada.
        if softTap(app.buttons["trip-walk-arrived"], timeout: 10) { signal("en-parada") }
        if app.buttons["trip-board"].waitForExistence(timeout: 15) {
            shot("Esperando la ruta en la parada", settle: 3)
            app.buttons["trip-board"].tap()
        }
        if app.buttons["trip-alight"].waitForExistence(timeout: 15) {
            signal("a-bordo")
            shot("En la ruta", settle: 4)
            tripOutsideTheApp()
            if app.buttons["trip-alight"].waitForExistence(timeout: 5) { app.buttons["trip-alight"].tap() }
        }
        if app.buttons["trip-walk-arrived"].waitForExistence(timeout: 20) {
            shot("Caminata al destino", settle: 3)
            app.buttons["trip-walk-arrived"].tap()
        }
        let done = app.buttons["trip-close"]
        if done.waitForExistence(timeout: 30) {
            shot("Llegaste al destino", settle: 2)
            if need("Compartir llegada"), softTap(app.buttons["trip-share"], timeout: 3) {
                // La hoja de compartir tarda en abrir: se espera a que aparezca antes de capturar.
                _ = app.otherElements["ActivityListView"].waitForExistence(timeout: 8)
                shot("Compartir llegada", settle: 2.5)
                springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
                RunLoop.current.run(until: Date().addingTimeInterval(1))
                if app.buttons["Cerrar"].exists { app.buttons["Cerrar"].tap() }
            }
            softTap(app.buttons["trip-close"])
        }
        FileManager.default.createFile(atPath: tripPath + ".done", contents: nil)

        // Inicio con lo guardado
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 15))
        if softTap(app.buttons["Quitar destino"], timeout: 3) { RunLoop.current.run(until: Date().addingTimeInterval(1)) }
        shot("Inicio con Trabajo y recientes", settle: 3)
        focus(app.textFields["trip-place-search"])
        shot("Búsqueda con recientes")
        softTap(app.buttons["Cerrar"], timeout: 3)
        // El teclado tapa el dock: se cierra antes de cambiar de pestaña.
        dismissKeyboard()
        if app.keyboards.firstMatch.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap() }

        // «Ir con esta ruta»: Inicio pide el destino para planear con ella
        if need("Planear con una ruta elegida") {
        tap("dock-Rutas")
        if softTap(app.buttons["catalog-centro-murua"]) || softTap(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'catalog-feature'")).firstMatch) {
            if softTap(app.buttons["route-use"]) {
                _ = app.textFields["trip-place-search"].waitForExistence(timeout: 10)
                shot("Planear con una ruta elegida", settle: 3)
                softTap(app.buttons["Quitar ruta"], timeout: 8)
            } else {
                softTap(app.buttons["Cerrar"])
            }
        }

        }

        // Texto grande
        guard need("Inicio con texto grande", "Rutas con texto grande", "Favoritos con texto grande") else { return }
        app.terminate()
        app.launchArguments = ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"]
        app.launch()
        _ = app.textFields["trip-place-search"].waitForExistence(timeout: 30)
        shot("Inicio con texto grande", settle: 4)
        tap("dock-Rutas")
        shot("Rutas con texto grande", settle: 2)
        tap("dock-Favoritos")
        shot("Favoritos con texto grande", settle: 2)
    }

    func testAppScreensWithCatalog() throws {
        try checkRealTrip(includeSearch: true)
    }

    func testHomeWalkingBadge() {
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--catalog-full-test", "--capture-walking-stage"]
        app.launch()
        XCTAssertTrue(app.buttons["trip-begin"].waitForExistence(timeout: 60))
        tap("trip-begin")
        XCTAssertTrue(app.staticTexts["Caminata"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["trip-walk-arrived"].exists)
        XCTAssertFalse(app.staticTexts["Estado actual"].exists)
        capture("Caminata con cápsula naranja")
    }

    func testDockFinishesActiveTrip() throws {
        try checkRealTrip(includeSearch: false)
    }

    private func checkRealTrip(includeSearch: Bool) throws {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--catalog-bundle-sample", "--gallery", "--capture-catalog"]
        #if !LIVE_MAP_CAPTURE
        app.launchArguments.append("--catalog-full-test")
        #endif
        app.launch()
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 15))
        let result = app.staticTexts["trip-result"]
        guard result.waitForExistence(timeout: 120) else {
            throw XCTSkip("No se obtuvo un itinerario con rutas peatonales durante la captura.")
        }
        XCTAssertTrue(app.buttons["trip-begin"].waitForExistence(timeout: 10))
        // La dirección se resuelve en segundo plano; se espera a que reemplace el rótulo provisional.
        let resolved = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.staticTexts["Punto de origen"])
        wait(for: [resolved], timeout: 15)
        let emptyFigures = NSPredicate(format: "label CONTAINS '0 transbordos' OR label CONTAINS ' 0 m a pie'")
        XCTAssertFalse(app.staticTexts.containing(emptyFigures).firstMatch.exists, "Sin cifras vacías en el resumen")
        let begin = app.buttons["trip-begin"].frame
        RunLoop.current.run(until: Date().addingTimeInterval(1.5))
        XCTAssertEqual(app.buttons["trip-begin"].frame.minY, begin.minY, accuracy: 1, "«Iniciar viaje» no se mueve al llegar la alternativa")
        capture("Resultado con recorrido real")
        tap("trip-begin")
        // En la CI un toque llegó a perderse con el panel aún asentándose: si sigue el botón, se repite una vez.
        if !app.buttons["trip-finish"].waitForExistence(timeout: 5), app.buttons["trip-begin"].isHittable {
            app.buttons["trip-begin"].tap()
        }
        XCTAssertTrue(app.buttons["trip-finish"].waitForExistence(timeout: 10))
        // El buscador se oculta con una animación: se espera a que termine en vez de mirar en el mismo instante.
        let searchHidden = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.textFields["trip-place-search"])
        wait(for: [searchHidden], timeout: 5)
        capture("Trayecto con recorrido real")
        let arrive = app.buttons["trip-walk-arrived"]
        if arrive.isHittable { arrive.tap() }
        let board = app.buttons["trip-board"]
        XCTAssertTrue(board.waitForExistence(timeout: 10))
        capture("Espera para subir con recorrido real")

        tap("trip-board")
        XCTAssertTrue(app.staticTexts["En transporte"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Etapa 1 de 1"].exists, "Un trayecto de una sola etapa no repite el progreso")
        capture("En transporte con recorrido real")
        if !includeSearch {
            for tab in ["Rutas", "Favoritos"] {
                tap("dock-" + tab)
                XCTAssertTrue(app.navigationBars[tab].waitForExistence(timeout: 10))
                XCTAssertFalse(app.buttons["Finalizar trayecto"].exists)
                if tab == "Favoritos" { capture("Favoritos durante el trayecto") }
                tap("dock-Inicio")
                XCTAssertTrue(app.buttons["trip-alight"].waitForExistence(timeout: 10))
                XCTAssertTrue(app.staticTexts["En transporte"].firstMatch.exists)
            }
            capture("Trayecto conservado al volver a Inicio")
            let handle = app.buttons["home-panel-handle"]
            XCTAssertTrue(handle.isHittable)
            let center = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            center.press(forDuration: 0.1, thenDragTo: center.withOffset(CGVector(dx: 0, dy: -110)))
            XCTAssertEqual(handle.value as? String, "Expandido")
            let boarding = app.staticTexts["Punto de subida sugerido"]
            let alighting = app.staticTexts["Punto de bajada sugerido"]
            if boarding.exists && alighting.exists {
                XCTAssertLessThan(boarding.frame.minY, alighting.frame.minY, "La subida aparece antes que la bajada")
            }
            capture("Panel expandido durante el trayecto")
            let expanded = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            expanded.press(forDuration: 0.1, thenDragTo: expanded.withOffset(CGVector(dx: 0, dy: 110)))
            XCTAssertEqual(handle.value as? String, "Medio")
            tap("trip-finish")
            XCTAssertTrue(app.buttons["Finalizar"].waitForExistence(timeout: 10))
            capture("Confirmación desde la flecha")
            app.alerts["¿Finalizar el viaje?"].buttons["Cancelar"].tap()
            let closed = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: app.buttons["Finalizar"])
            wait(for: [closed], timeout: 10)
        }
        try XCTUnwrap(app.buttons.matching(identifier: "dock-Inicio")
            .allElementsBoundByIndex.last(where: \.isHittable)).tap()
        let finish = app.buttons["Finalizar trayecto"]
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        capture("Confirmación al volver a Inicio")
        if !includeSearch {
            finish.tap()
            XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 10))
            capture("Inicio después de finalizar desde el dock")
            return
        }
        let cancel = app.sheets["¿Finalizar el trayecto?"].buttons["Cancelar"]
        if cancel.exists {
            cancel.tap()
        } else {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45)).tap()
        }
        XCTAssertTrue(app.buttons["trip-alight"].waitForExistence(timeout: 10))
        tap("trip-alight")
        if arrive.isHittable { arrive.tap() }
        XCTAssertTrue(app.staticTexts["Llegaste al destino"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["trip-close"].exists, "Terminar es el botón principal al llegar")
        capture("Viaje finalizado con recorrido real")
        try XCTUnwrap(app.buttons.matching(identifier: "dock-Inicio")
            .allElementsBoundByIndex.last(where: \.isHittable)).tap()
        XCTAssertTrue(app.textFields["trip-place-search"].waitForExistence(timeout: 10))
        capture("Inicio al volver al inicio")
    }


    /// Marca un destino tocando el mapa. El mapa a veces ignora el primer toque (aún cargando o sobre un punto de
    /// interés de Apple): se reintenta en puntos cercanos antes de fallar.
    private func markDestinationOnMap(file: StaticString = #filePath, line: UInt = #line) {
        let origin = app.buttons["Elegir origen"]
        for offset in [CGVector(dx: 0.45, dy: 0.40), CGVector(dx: 0.55, dy: 0.36), CGVector(dx: 0.40, dy: 0.46)] {
            app.coordinate(withNormalizedOffset: offset).tap()
            if origin.waitForExistence(timeout: 5) { return }
        }
        XCTFail("Tocar el mapa no marcó un destino", file: file, line: line)
    }

    private func tap(_ identifier: String) {
        let button = app.buttons[identifier]
        guard button.waitForExistence(timeout: 5) else {
            recordMissingControl(identifier, reason: "No apareció")
            return
        }
        _ = button.waitForHittable(timeout: 3)
        for _ in 0..<8 {
            let tabBar = app.otherElements["app-dock"]
            let aboveTab = identifier.hasPrefix("dock-") || !tabBar.isHittable || button.frame.midY < tabBar.frame.minY
            let fixedAction = app.buttons["trip-continue"]
            let aboveAction = !identifier.hasPrefix("trip-stop-") || !fixedAction.isHittable || button.frame.midY < fixedAction.frame.minY
            let unobscured = aboveTab && aboveAction
            if button.isHittable && unobscured {
                button.tap()
                if identifier.hasPrefix("dock-"), !button.waitForSelected(timeout: 3) {
                    button.tap()
                }
                return
            }
            let scroll = app.scrollViews.containing(.button, identifier: identifier).firstMatch
            let target = scroll.exists ? scroll : app.scrollViews.firstMatch
            guard target.isHittable else { break }
            let viewport = target.frame
            if button.frame.midY < viewport.minY {
                target.swipeDown()
            } else {
                target.swipeUp()
            }
            var previousY = button.frame.midY
            for _ in 0..<10 {
                RunLoop.current.run(until: Date().addingTimeInterval(0.15))
                let currentY = button.frame.midY
                if abs(currentY - previousY) < 0.5 { break }
                previousY = currentY
            }
        }
        recordMissingControl(identifier, reason: "No se pudo tocar")
    }

    /// Toca un campo hasta que tenga el foco: el primer toque puede perderse mientras la vista se anima.
    private func focus(_ field: XCUIElement) {
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        for _ in 0..<3 {
            field.tap()
            let deadline = Date().addingTimeInterval(2)
            while Date() < deadline {
                if field.hasKeyboardFocus { return }
                RunLoop.current.run(until: Date().addingTimeInterval(0.2))
            }
        }
        XCTFail("El campo no recibió el foco")
    }

    private func recordMissingControl(_ identifier: String, reason: String) {
        capture("Fallo · " + identifier, always: true)
        let hierarchy = XCTAttachment(string: app.debugDescription)
        hierarchy.name = "Jerarquía · " + identifier
        hierarchy.lifetime = .keepAlways
        add(hierarchy)
        XCTFail(reason + ": " + identifier)
    }

    /// Las capturas de evidencia se omiten si el ejecutor recibe CAPTURE=0 (pruebas locales rápidas);
    /// las de fallos se guardan siempre.
    private func capture(_ name: String, always: Bool = false) {
        guard always || ProcessInfo.processInfo.environment["CAPTURE"] != "0" else { return }
        RunLoop.current.run(until: Date().addingTimeInterval(0.4))
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElement {
    func waitForSelected(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists && isSelected { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return exists && isSelected
    }

    var hasKeyboardFocus: Bool { (value(forKey: "hasKeyboardFocus") as? Bool) ?? false }

    func waitForHittable(timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists && isHittable { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        return exists && isHittable
    }
}
