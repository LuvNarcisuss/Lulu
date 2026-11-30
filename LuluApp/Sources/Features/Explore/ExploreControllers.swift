import UIKit
import MapKit
import MapLibre
import SafariServices

private final class DestinationPin: NSObject, MLNAnnotation {
    let place: Record
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: place.number("latitude"), longitude: place.number("longitude")) }
    var title: String? { place.string("name") }
    var subtitle: String? { place.string("city") + ", " + place.string("country") }
    init(_ place: Record) { self.place = place }
}

final class ExploreController: TravelScreen, MLNMapViewDelegate, UIPopoverPresentationControllerDelegate, UIGestureRecognizerDelegate {
    override var usesScrolling: Bool { false }
    private let mapStyleURL = Bundle.main.url(forResource: "ExploreMapStyle", withExtension: "json")
    private lazy var map: MLNMapView = {
        if let mapStyleURL { return MLNMapView(frame: .zero, styleURL: mapStyleURL) }
        return MLNMapView(frame: .zero, styleJSON: #"{"version":8,"sources":{},"layers":[]}"#)
    }()
    private let list = UIScrollView()
    private let results = column(spacing: 16)
    private let pane = UIView()
    private lazy var filterButton: UIButton = iconButton("icon-filter", label: "Destination filters") { [weak self] in
        guard let self else { return }
        self.showFilters(from: self.filterButton)
    }
    private let mapStatus = text("No places found", 16)
    private lazy var retryMap = action("Retry map", icon: "icon-refresh", filled: false) { [weak self] in
        self?.updateProblem(nil, for: "map")
        self?.map.reloadStyle(nil)
    }
    private lazy var mapNotice = card([mapStatus, retryMap])
    private let mapSelection = column()
    private var mapLoadFailed = false
    private var noMapResults = false
    private var query = ""
    private var region = "All"
    private var category = "All places"
    private var priceFilter = "All prices"
    private var discoveryOrder: [String] = []
    private var refreshingDestinations = false
    private let destinationRefresh = UIRefreshControl()
    private let mapRefreshStatus = text("Pull to refresh", 14, color: Palette.teal)
    private lazy var mapPull = UIPanGestureRecognizer(target: self, action: #selector(pulledMap(_:)))
    private var showSearch = false
    private var mappedIDs: [String] = []
    private var needsPinFit = false
    private var showingMap = true
    override func viewDidLoad() {
        title = "Explore"
        content.spacing = 12
        mapLoadFailed = mapStyleURL == nil
        map.delegate = self
        map.showsCompassView = false
        map.showsScale = false
        map.layer.cornerRadius = 26
        map.clipsToBounds = true
        configurePanes()
        super.viewDidLoad()
        let bottom = content.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12)
        bottom.priority = .defaultHigh
        bottom.isActive = true
        navigationItem.rightBarButtonItem = UIBarButtonItem(customView: iconButton("icon-search", label: "Search destinations") { [weak self] in
            self?.showSearch.toggle(); self?.query = ""; self?.render()
        })
    }

    private func configurePanes() {
        list.keyboardDismissMode = .interactive
        list.contentInsetAdjustmentBehavior = .never
        list.alwaysBounceVertical = true
        destinationRefresh.tintColor = Palette.teal
        destinationRefresh.addAction(UIAction { [weak self] _ in self?.refreshDestinations() }, for: .valueChanged)
        list.refreshControl = destinationRefresh
        mapPull.delegate = self
        mapPull.maximumNumberOfTouches = 1
        for gesture in map.gestureRecognizers ?? [] where gesture is UIPanGestureRecognizer {
            gesture.require(toFail: mapPull)
        }
        map.addGestureRecognizer(mapPull)
        for child in [map, list] as [UIView] {
            child.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(child)
            NSLayoutConstraint.activate([
                child.leadingAnchor.constraint(equalTo: pane.leadingAnchor),
                child.trailingAnchor.constraint(equalTo: pane.trailingAnchor),
                child.topAnchor.constraint(equalTo: pane.topAnchor),
                child.bottomAnchor.constraint(equalTo: pane.bottomAnchor)
            ])
        }
        mapRefreshStatus.isHidden = true
        mapRefreshStatus.isUserInteractionEnabled = false
        mapRefreshStatus.backgroundColor = Palette.paper
        mapRefreshStatus.textAlignment = .center
        mapRefreshStatus.translatesAutoresizingMaskIntoConstraints = false
        pane.addSubview(mapRefreshStatus)
        NSLayoutConstraint.activate([
            mapRefreshStatus.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            mapRefreshStatus.topAnchor.constraint(equalTo: pane.topAnchor, constant: 12),
            mapRefreshStatus.widthAnchor.constraint(equalTo: pane.widthAnchor, multiplier: 0.65),
            mapRefreshStatus.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])
        results.translatesAutoresizingMaskIntoConstraints = false
        list.addSubview(results)
        let listContent = list.contentLayoutGuide
        for overlay in [mapNotice, mapSelection] {
            overlay.translatesAutoresizingMaskIntoConstraints = false
            pane.addSubview(overlay)
        }
        NSLayoutConstraint.activate([
            results.leadingAnchor.constraint(equalTo: listContent.leadingAnchor),
            results.trailingAnchor.constraint(equalTo: listContent.trailingAnchor),
            results.topAnchor.constraint(equalTo: listContent.topAnchor),
            results.bottomAnchor.constraint(equalTo: listContent.bottomAnchor),
            results.widthAnchor.constraint(equalTo: list.frameLayoutGuide.widthAnchor),
            mapNotice.topAnchor.constraint(equalTo: pane.topAnchor, constant: 16),
            mapNotice.centerXAnchor.constraint(equalTo: pane.centerXAnchor),
            mapNotice.widthAnchor.constraint(lessThanOrEqualTo: pane.widthAnchor, constant: -32),
            mapSelection.leadingAnchor.constraint(equalTo: pane.leadingAnchor, constant: 12),
            mapSelection.trailingAnchor.constraint(equalTo: pane.trailingAnchor, constant: -12),
            mapSelection.bottomAnchor.constraint(equalTo: pane.bottomAnchor, constant: -44)
        ])
    }

    override func render() {
        guard !refreshingDestinations else { return }
        if presentedViewController is DestinationFiltersController {
            renderResults()
            return
        }
        super.render()
        if showSearch {
            let search = input("Search places, cities or countries", value: query)
            search.clearButtonMode = .whileEditing
            search.addAction(UIAction { [weak self, weak search] _ in self?.query = search?.text ?? ""; self?.renderResults() }, for: .editingChanged)
            content.addArrangedSubview(search)
        }
        let mapToggle = action(showingMap ? "Show list" : "Show map", icon: showingMap ? "icon-location" : "icon-map", filled: false) { [weak self] in
            guard let self else { return }
            self.showingMap.toggle()
            if !self.showingMap, let selected = self.map.selectedAnnotations.first {
                self.map.deselectAnnotation(selected, animated: false)
            }
            self.render()
        }
        mapToggle.accessibilityLabel = showingMap ? "Show destination list" : "Show destination map"
        filterButton.accessibilityValue = "\(region == "All" ? "All regions" : region), \(category), \(priceFilter)"
        let hasFilters = region != "All" || category != "All places" || priceFilter != "All prices"
        filterButton.backgroundColor = hasFilters ? Palette.ochre.withAlphaComponent(0.6) : Palette.paper
        content.addArrangedSubview(line([mapToggle, filterButton], spacing: 8))
        content.addArrangedSubview(pane)
        map.isHidden = !showingMap
        list.isHidden = showingMap
        mapSelection.isHidden = !showingMap || mapSelection.arrangedSubviews.isEmpty
        renderResults()
    }

    private func showFilters(from button: UIButton) {
        guard presentedViewController == nil else { return }
        view.endEditing(true)
        let filters = DestinationFiltersController(region: region, category: category, price: priceFilter) { [weak self] region, category, price in
            guard let self, self.region != region || self.category != category || self.priceFilter != price else { return }
            self.region = region
            self.category = category
            self.priceFilter = price
            self.list.setContentOffset(.zero, animated: false)
            self.render()
        }
        filters.loadViewIfNeeded()
        if let popover = filters.popoverPresentationController {
            popover.sourceView = button
            popover.sourceRect = button.bounds
            popover.permittedArrowDirections = .up
            popover.backgroundColor = Palette.cream
            popover.delegate = self
        }
        present(filters, animated: !UIAccessibility.isReduceMotionEnabled)
    }

    func adaptivePresentationStyle(for controller: UIPresentationController, traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard showingMap, needsPinFit, !map.bounds.isEmpty, let annotations = map.annotations else { return }
        needsPinFit = false
        if let single = annotations.first, annotations.count == 1 {
            map.setCenter(single.coordinate, zoomLevel: 13, animated: !UIAccessibility.isReduceMotionEnabled)
        } else {
            map.showAnnotations(annotations, animated: !UIAccessibility.isReduceMotionEnabled)
        }
    }
    private var destinations: [Record] {
        let matching = store.visiblePlaces.filter { place in
            (region == "All" || place.string("region") == region) &&
            matchesCategory(place.string("category")) && matchesPrice(place.id) &&
            (query.isEmpty || [place.string("name"), place.string("city"), place.string("country")].joined(separator: " ").localizedCaseInsensitiveContains(query))
        }
        return orderedDiscovery(matching, order: discoveryOrder)
    }
    private func matchesPrice(_ placeID: String) -> Bool {
        guard priceFilter != "All prices" else { return true }
        guard let offer = destinationGuideOffer(placeID, store: store) else { return false }
        return priceFilter == "Free" ? offer.int("price_coins") == 0 : offer.int("price_coins") > 0
    }

    private func refreshDestinations() {
        guard !refreshingDestinations else { return }
        let previous = destinations.first?.id
        refreshingDestinations = true
        mapRefreshStatus.text = "Refreshing…"
        mapRefreshStatus.isHidden = !showingMap
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.refreshingDestinations = false
                self.destinationRefresh.endRefreshing()
                self.mapRefreshStatus.isHidden = true
            }
            do {
                try await self.store.refresh()
                if self.store.isAuthenticated { try await self.store.refreshCoinState() }
                self.discoveryOrder = nextDiscoveryOrder(self.destinations, after: previous)
                self.refreshingDestinations = false
                self.render()
                self.list.setContentOffset(.zero, animated: false)
                if self.showingMap, let first = self.destinations.first,
                   let pin = self.map.annotations?.compactMap({ $0 as? DestinationPin }).first(where: { $0.place.id == first.id }) {
                    self.needsPinFit = false
                    self.map.setCenter(pin.coordinate, zoomLevel: 11, animated: !UIAccessibility.isReduceMotionEnabled)
                    self.map.selectAnnotation(pin, animated: false, completionHandler: nil)
                }
            } catch is CancellationError { }
            catch { self.notice(error.localizedDescription) }
        }
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === mapPull else { return true }
        let velocity = mapPull.velocity(in: map)
        let originY = mapPull.location(in: map).y - mapPull.translation(in: map).y
        return showingMap && !refreshingDestinations && originY <= 52 && velocity.y > abs(velocity.x)
    }

    @objc private func pulledMap(_ gesture: UIPanGestureRecognizer) {
        let ready = gesture.translation(in: map).y >= 80
        switch gesture.state {
        case .began, .changed:
            mapRefreshStatus.text = ready ? "Release to refresh" : "Pull to refresh"
            mapRefreshStatus.isHidden = false
        case .ended:
            mapRefreshStatus.isHidden = true
            if ready { refreshDestinations() }
        case .cancelled, .failed:
            mapRefreshStatus.isHidden = true
        default: break
        }
    }

    private func matchesCategory(_ value: String) -> Bool {
        switch category {
        case "All places": return true
        case "Nature": return ["Nature", "Mountains", "National Park"].contains(value)
        case "Culture": return ["Heritage", "Architecture"].contains(value)
        case "Coast": return ["Coast", "Waterfront"].contains(value)
        default: return value == category
        }
    }
    private func renderResults() {
        let places = destinations
        noMapResults = places.isEmpty
        updateMapNotice()
        if showingMap {
            let ids = places.map(\.id)
            guard ids != mappedIDs else {
                if let selected = map.selectedAnnotations.first { mapView(map, didSelect: selected) }
                return
            }
            mappedIDs = ids
            if let annotations = map.annotations { map.removeAnnotations(annotations) }
            clearMapSelection()
            map.addAnnotations(places.map(DestinationPin.init))
            needsPinFit = !places.isEmpty
            view.setNeedsLayout()
        } else {
            renderList(places)
        }
    }

    private func renderList(_ places: [Record]) {
        results.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard store.hasLoadedCatalog else {
            results.addArrangedSubview(text("Loading destinations…", 21, display: true))
            return
        }
        results.addArrangedSubview(text("\(places.count) places to explore", 21, display: true))
        if places.isEmpty {
            results.addArrangedSubview(card([text("No places found", 23, display: true), text("Try another region or a shorter search.", 16, color: Palette.muted)]))
        }
        for place in places {
            let openGuide = { [weak self] in
                guard let self else { return }
                self.openPlaceGuide(place.id, store: self.store)
            }
            let cover = destinationGuideCover(place, store: store, height: 185, onOpen: openGuide)
            var views: [UIView] = [
                cover,
                line([text(place.string("name"), 24, display: true), text(place.string("category"), 13, color: Palette.muted)]),
                text(place.string("city") + ", " + place.string("country"), 15, color: Palette.muted),
                text(place.string("summary"), 16)
            ]
            if let publisherID = guidePublisherID(place: place, offer: destinationGuideOffer(place.id, store: store), store: store) {
                views.append(publisherIdentity(publisherID, store: store) { [weak self] in
                    guard let self else { return }
                    self.push(PublicProfileController(store: self.store, profileID: publisherID))
                })
            }
            let prices = store.guideOffers.filter { $0.string("place_id") == place.id && $0.string("status") == "published" }.map { $0.int("price_coins") }
            if let lowest = prices.min() {
                let summary = lowest > 0 ? "Guides from \(lowest) coins" : (prices.contains { $0 > 0 } ? "Free and paid guides" : "Free guides")
                views.append(text(summary, 14, color: Palette.teal))
            }
            views.append(action("Explore this place", icon: "icon-route", filled: false, openGuide))
            results.addArrangedSubview(destinationGuideCard(views, onOpen: openGuide))
        }
    }
    private func updateMapNotice() {
        mapStatus.text = store.hasLoadedCatalog ? "No places found" : "Loading destinations…"
        updateProblem(showingMap && mapLoadFailed ? "The street map could not be loaded." : nil, for: "map")
        mapStatus.isHidden = mapLoadFailed || !noMapResults
        retryMap.isHidden = !mapLoadFailed || mapStyleURL == nil
        mapNotice.isHidden = !showingMap || (mapStatus.isHidden && retryMap.isHidden)
    }

    func mapViewDidFailLoadingMap(_ mapView: MLNMapView, withError error: Error) {
        mapLoadFailed = true
        updateMapNotice()
    }

    func mapViewDidFinishLoadingMap(_ mapView: MLNMapView) {
        mapLoadFailed = mapStyleURL == nil
        updateMapNotice()
    }

    func mapView(_ mapView: MLNMapView, imageFor annotation: MLNAnnotation) -> MLNAnnotationImage? {
        if let cached = mapView.dequeueReusableAnnotationImage(withIdentifier: "destination") { return cached }
        guard let image = UIImage(named: "icon-location")?.preparingThumbnail(of: CGSize(width: 38, height: 44)) else { return nil }
        return MLNAnnotationImage(image: image, reuseIdentifier: "destination")
    }

    func mapView(_ mapView: MLNMapView, didSelect annotation: MLNAnnotation) {
        guard let pin = annotation as? DestinationPin else { return }
        clearMapSelection()
        let open = iconButton("icon-route", label: "Open destination") { [weak self] in
            guard let self else { return }
            self.openPlaceGuide(pin.place.id, store: self.store)
        }
        let summary = column([
            text(pin.place.string("name"), 21, display: true),
            text(pin.subtitle ?? "", 14, color: Palette.muted)
        ], spacing: 4)
        var details: [UIView] = [line([summary, open])]
        if let publisherID = guidePublisherID(place: pin.place, offer: destinationGuideOffer(pin.place.id, store: store), store: store) {
            details.append(publisherIdentity(publisherID, store: store) { [weak self] in
                guard let self else { return }
                self.push(PublicProfileController(store: self.store, profileID: publisherID))
            })
        }
        mapSelection.addArrangedSubview(destinationGuideCard(details) { [weak self] in
            guard let self else { return }
            self.openPlaceGuide(pin.place.id, store: self.store)
        })
        mapSelection.isHidden = !showingMap
    }

    func mapView(_ mapView: MLNMapView, didDeselect annotation: MLNAnnotation) {
        clearMapSelection()
    }

    private func clearMapSelection() {
        mapSelection.arrangedSubviews.forEach { $0.removeFromSuperview() }
        mapSelection.isHidden = true
    }
}

private final class DestinationFiltersController: UIViewController {
    private let region: String
    private let category: String
    private let price: String
    private let onSelect: (String, String, String) -> Void

    init(region: String, category: String, price: String, onSelect: @escaping (String, String, String) -> Void) {
        self.region = region
        self.category = category
        self.price = price
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Palette.cream
        let body = column(spacing: 6)
        body.addArrangedSubview(text("Region", 17, display: true))
        body.addArrangedSubview(options(["All", "Europe", "North America"], selected: region) { [weak self] value in
            guard let self else { return }
            self.choose(region: value, category: self.category, price: self.price)
        })
        body.addArrangedSubview(text("Category", 17, display: true))
        for row in [["All places", "City", "Coast"], ["Nature", "Culture"]] {
            body.addArrangedSubview(options(row, selected: category) { [weak self] value in
                guard let self else { return }
                self.choose(region: self.region, category: value, price: self.price)
            })
        }

        body.addArrangedSubview(text("Guide price", 17, display: true))
        body.addArrangedSubview(options(["All prices", "Free", "Paid"], selected: price) { [weak self] value in
            guard let self else { return }
            self.choose(region: self.region, category: self.category, price: value)
        })

        body.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(body)
        let margins = view.layoutMarginsGuide
        view.insetsLayoutMarginsFromSafeArea = false
        view.directionalLayoutMargins = .init(top: 12, leading: 12, bottom: 12, trailing: 12)
        NSLayoutConstraint.activate([
            body.topAnchor.constraint(equalTo: margins.topAnchor),
            body.leadingAnchor.constraint(equalTo: margins.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: margins.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: margins.bottomAnchor)
        ])
        let width: CGFloat = 284
        let size = body.systemLayoutSizeFitting(
            CGSize(width: width - 24, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        preferredContentSize = CGSize(width: width, height: ceil(size.height) + 24)
    }

    private func choose(region: String, category: String, price: String) {
        dismiss(animated: !UIAccessibility.isReduceMotionEnabled) { [onSelect] in onSelect(region, category, price) }
    }

    private func options(_ titles: [String], selected: String, change: @escaping (String) -> Void) -> UIStackView {
        let buttons = titles.map { title in
            let label = title == "North America" ? "N. America" : title
            let button = action(label, filled: title == selected) { change(title) }
            button.configuration?.contentInsets = .init(top: 7, leading: 6, bottom: 7, trailing: 6)
            button.accessibilityLabel = title == "All" ? "All regions" : title
            if title == selected { button.accessibilityTraits.insert(.selected) }
            return button
        }
        let row = line(buttons, spacing: 5)
        row.alignment = .fill
        row.distribution = .fillEqually
        return row
    }
}

final class PlaceController: TravelScreen {
    private let placeID: String
    private let preferredGuideID: String?
    init(store: TravelStore, placeID: String, preferredGuideID: String? = nil) {
        self.placeID = placeID; self.preferredGuideID = preferredGuideID; super.init(store: store)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func render() {
        super.render()
        guard let place = store.visiblePlaces.first(where: { $0.id == placeID }) else {
            navigationItem.rightBarButtonItems = nil
            updateProblem("This guide is unavailable. You can restore hidden guides in Settings.", for: "place")
            return
        }
        updateProblem(nil, for: "place")
        title = place.string("city", fallback: "Destination")
        let report = iconButton("icon-report", label: "Report guide") { [weak self] in
            guard let self, self.requireAccount() else { return }
            self.push(ReportController(store: self.store, kind: "place", targetID: self.placeID))
        }
        let hide = iconButton("icon-block", label: "Hide guide") { [weak self] in self?.hideGuide() }
        navigationItem.rightBarButtonItems = [UIBarButtonItem(customView: hide), UIBarButtonItem(customView: report)]
        content.addArrangedSubview(remoteImage(place.string("photo_path"), store: store, height: 275, radius: 28))
        content.addArrangedSubview(text(place.string("name"), 36, display: true))
        content.addArrangedSubview(text(place.string("city") + " · " + place.string("country") + " · " + place.string("category"), 15, color: Palette.muted))
        content.addArrangedSubview(text(place.string("summary"), 18))
        let saved = store.rows("saved_places").contains { $0.string("place_id") == placeID }
        content.addArrangedSubview(line([
            action(saved ? "Saved" : "Save place", icon: saved ? "icon-save" : "icon-save-outline", filled: false) { [weak self] in
                guard let self, self.requireAccount() else { return }
                self.run { try await self.store.perform("place.save", ["place_id": .string(self.placeID), "enabled": .bool(!saved)]) }
            },
            action("Add to journey", icon: "icon-journeys") { [weak self] in
                guard let self, self.requireAccount() else { return }
                self.push(JourneyPickerController(store: self.store, placeID: self.placeID))
            }
        ]))
        content.addArrangedSubview(card([
            text("Before you go", 24, display: true),
            text(place.string("best_time", fallback: "Plan around the weather and current local advice."), 16),
            text(place.string("practical_tip", fallback: "Check the official destination website before setting out."), 16, color: Palette.muted),
            action("Directions in Maps", icon: "icon-map", filled: false) {
                let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: place.number("latitude"), longitude: place.number("longitude"))))
                item.name = place.string("name")
                item.openInMaps()
            }
        ]))
        content.addArrangedSubview(text("A good way to explore", 28, display: true))
        let guides = store.rows("guides").filter { $0.string("place_id") == placeID }
        let offers = store.guideOffers.filter {
            $0.string("place_id") == placeID &&
            ($0.string("status") == "published" || (store.isAuthenticated && $0.string("author_id") == store.userID)) &&
            ($0.string("author_id").isEmpty || !isBlocked($0.string("author_id"), store: store))
        }
        let orderedOffers = offers.sorted {
            let left = $0.string("guide_id") == preferredGuideID ? 0 : 1
            let right = $1.string("guide_id") == preferredGuideID ? 0 : 1
            return left == right ? $0.string("guide_id") < $1.string("guide_id") : left < right
        }
        if !store.isAuthenticated || store.hasCoinState {
            let reported = Set(store.rows("reports").filter { $0.string("target_kind") == "guide" }.map { $0.string("target_id") })
            for offer in orderedOffers where !reported.contains(offer.string("guide_id")) {
                let guide = guides.first { $0.id == offer.string("guide_id") }
                content.addArrangedSubview(guideCard(offer, guide: guide))
            }
        } else {
            content.addArrangedSubview(action("Refresh guide prices", icon: "icon-refresh", filled: false) { [weak self] in
                guard let self else { return }
                self.run { try await self.store.refreshCoinState() }
            })
        }
        content.addArrangedSubview(action("Write a guide for this place", icon: "icon-add", filled: false) { [weak self] in
            guard let self, self.requireAccount() else { return }
            self.push(GuideEditorController(store: self.store, place: place))
        })
        let clips = store.rows("clips").filter { $0.string("place_id") == placeID }
        if !clips.isEmpty {
            content.addArrangedSubview(text("See it in motion", 27, display: true))
            for (index, clip) in clips.enumerated() {
                content.addArrangedSubview(action(clip.string("title"), icon: "icon-shorts", filled: false) { [weak self] in guard let self else { return }; self.push(ClipFeedController(store: self.store, clips: clips, initialIndex: index)) })
            }
        }
        content.addArrangedSubview(action("Share this destination", icon: "icon-share", filled: false) { [weak self] in
            guard let self else { return }
            var values: [Any] = [place.string("name") + " — " + place.string("summary")]
            if let url = URL(string: place.string("source_url")), url.scheme == "https" { values.append(url) }
            self.share(values)
        })
    }
    private func guideCard(_ offer: Record, guide: Record?) -> UIView {
        let author = offer.string("author_id")
        let mine = store.isAuthenticated && author == store.userID
        let guideID = offer.string("guide_id")
        guard let price = offer.nonnegativeCount("price_coins") else {
            return card([text(offer.string("title"), 24, display: true), text("Price unavailable", 14, color: Palette.muted)])
        }
        var views: [UIView] = []
        if let place = store.visiblePlaces.first(where: { $0.id == placeID }),
           let publisherID = guidePublisherID(place: place, offer: offer, store: store) {
            views.append(publisherIdentity(publisherID, store: store) { [weak self] in
                guard let self else { return }
                self.push(PublicProfileController(store: self.store, profileID: publisherID))
            })
        }
        if offer.bool("retained_community") {
            views.append(text("Community guide", 14, color: Palette.muted))
        }
        if mine {
            views.append(text("Status: " + offer.string("status").capitalized, 14, color: Palette.muted))
        }
        let hasAccess = price == 0 || store.payments.hasGuideAccess(to: offer)
        let priceLabel = price == 0 ? "Free" : (hasAccess ? "Unlocked" : "\(price) coins")
        views.append(text(priceLabel, 14, color: Palette.teal))
        if hasAccess,
           let readableGuide = guide ?? (store.isAuthenticated ? store.payments.localGuideContent(for: offer) : nil) {
            views += guideContent(readableGuide)
        } else {
            views.append(text(offer.string("title"), 24, display: true))
            views.append(text(offer.string("preview"), 16))
            if price > 0 && !hasAccess && !mine {
                views.append(action("Unlock for \(price) coins", icon: "icon-wallet") { [weak self] in
                    guard let self else { return }
                    self.openPlaceGuide(self.placeID, store: self.store, guideID: guideID) { [weak self] in
                        self?.render()
                    }
                })
            } else {
                views.append(action("Refresh guide", icon: "icon-refresh", filled: false) { [weak self] in
                    guard let self else { return }
                    self.run { try await self.store.refresh() }
                })
            }
        }
        if mine {
            views.append(action("Edit coin price", icon: "icon-edit", filled: false) { [weak self] in
                guard let self else { return }
                self.push(GuideEditorController(store: self.store, offer: offer))
            })
        } else if !author.isEmpty {
            views.append(action("Guide safety", icon: "icon-more", filled: false) { [weak self] in
                self?.showGuideSafety(guideID: guideID, author: author)
            })
        }
        return card(views)
    }

    private func guideContent(_ guide: Record) -> [UIView] {
        var views: [UIView] = [text(guide.string("title"), 25, display: true), text(guide.string("intro"), 17)]
        for section in guide.records("sections") {
            views.append(text(section.string("title"), 20, display: true))
            views.append(text(section.string("body"), 16))
        }
        let source = guide.string("source_url")
        if !source.isEmpty {
            views.append(text("Original travel notes informed by \(guide.string("source_name")). Conditions, reservations and opening times can change.", 13, color: Palette.muted))
            views.append(action("Read the official guide", icon: "icon-globe", filled: false) { [weak self] in self?.openSource(source) })
        }
        return views
    }

    private func showGuideSafety(guideID: String, author: String) {
        guard requireAccount() else { return }
        let dialog = TravelDialogController(title: "Guide safety", message: "Report this guide or block its author.", choices: [
            ("Report guide", false, { [weak self] in
                guard let self else { return }
                self.push(ReportController(store: self.store, kind: "guide", targetID: guideID))
            }),
            ("Block author", true, { [weak self] in
                guard let self else { return }
                self.run {
                    try await self.store.perform("safety.block", ["profile_id": .string(author), "enabled": .bool(true)])
                    self.showBlockSuccess()
                    try await self.store.refreshCoinState()
                }
            }),
            ("Cancel", false, {})
        ])
        present(dialog, animated: true)
    }

    private func hideGuide() {
        guard requireAccount() else { return }
        confirm("Hide this guide?", message: "It will be hidden from your map, guide list and saved guides. You can restore it in Settings.", actionTitle: "Hide guide") { [weak self] in
            guard let self else { return }
            self.run {
                try await self.store.perform("safety.hide_place", ["place_id": .string(self.placeID), "enabled": .bool(true)])
                if self.navigationController?.topViewController === self {
                    self.navigationController?.popViewController(animated: true)
                }
            }
        }
    }

    private func openSource(_ value: String) {
        guard let url = URL(string: value), url.scheme == "https" else { notice("The source link is unavailable."); return }
        present(SFSafariViewController(url: url), animated: true)
    }
}

final class MyGuidesController: TravelScreen {
    override func viewDidLoad() {
        super.viewDidLoad()
        run { try await self.store.refreshCoinState() }
    }

    override func render() {
        super.render()
        title = "My guides"
        appendMyGuides()
    }
}

@MainActor
extension TravelScreen {
    func appendMyGuides() {
        let mine = store.guideOffers.filter { $0.string("author_id") == store.userID }
        if mine.isEmpty && store.hasCoinState {
            content.addArrangedSubview(text("Choose a destination in Explore to write your first guide.", color: Palette.muted))
        }
        for offer in mine {
            let price = offer.int("price_coins")
            content.addArrangedSubview(card([
                text(offer.string("title"), 23, display: true),
                text(offer.string("status").capitalized + " · " + (price == 0 ? "Free" : "\(price) coins"), color: Palette.muted),
                action("Edit coin price", icon: "icon-edit", filled: false) { [weak self] in
                    guard let self else { return }
                    self.push(GuideEditorController(store: self.store, offer: offer))
                }
            ]))
        }
        content.addArrangedSubview(action("Refresh guides", icon: "icon-refresh", filled: false) { [weak self] in
            guard let self else { return }
            self.run { try await self.store.refreshCoinState() }
        })
    }
}

private final class GuideEditorController: TravelScreen {
    private let place: Record?
    private let offer: Record?
    private let guideID = UUID().uuidString.lowercased()
    private let guideTitle = input("Guide title")
    private let preview = multilineInput("Short preview", height: 104)
    private let body = multilineInput("Travel notes", height: 210)
    private let price = input("0 for a free guide", value: "0")
    private let rights = UISwitch()

    init(store: TravelStore, place: Record) {
        self.place = place
        offer = nil
        super.init(store: store)
    }

    init(store: TravelStore, offer: Record) {
        place = nil
        self.offer = offer
        super.init(store: store)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is unavailable") }

    override func viewDidLoad() {
        automaticRefresh = false
        price.keyboardType = .numberPad
        if let offer { price.text = String(offer.int("price_coins")) }
        super.viewDidLoad()
    }

    override func render() {
        super.render()
        title = offer == nil ? "Write a guide" : "Edit coin price"
        if let place {
            content.addArrangedSubview(text(place.string("name"), 27, display: true))
            content.addArrangedSubview(guideTitle)
            content.addArrangedSubview(text("Preview · 10 to 500 characters", 14, color: Palette.muted))
            content.addArrangedSubview(preview)
            content.addArrangedSubview(text("Travel notes · 40 to 8,000 characters", 14, color: Palette.muted))
            content.addArrangedSubview(body)
            rights.accessibilityLabel = "I wrote this guide and have the right to publish it"
            content.addArrangedSubview(line([text("I wrote this guide and have the right to publish it.", 14), rights]))
            content.addArrangedSubview(text("Your guide is submitted for review before it appears publicly.", 14, color: Palette.muted))
        } else if let offer {
            content.addArrangedSubview(text(offer.string("title"), 24, display: true))
        }
        content.addArrangedSubview(text("Coin price", 20, display: true))
        content.addArrangedSubview(text("Enter a whole number from 0 to 10,000. A price of 0 makes the guide free.", 15, color: Palette.muted))
        content.addArrangedSubview(price)
        content.addArrangedSubview(action(offer == nil ? "Submit guide" : "Save price", icon: "icon-check") { [weak self] in self?.save() })
    }

    private func save() {
        view.endEditing(true)
        guard let amount = Int(price.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""),
              (0...10000).contains(amount) else {
            notice("Enter a whole coin price from 0 to 10,000.")
            return
        }
        let priceValue = JSONValue.number(Double(amount))
        if let offer {
            run {
                try await self.store.perform("guide.price", ["target_guide": .string(offer.string("guide_id")), "coin_price": priceValue])
                if self.navigationController?.topViewController === self {
                    self.navigationController?.popViewController(animated: true)
                }
            }
            return
        }
        guard let place else { return }
        let name = guideTitle.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let excerpt = preview.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = body.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (3...100).contains(name.count), (10...500).contains(excerpt.count), (40...8000).contains(notes.count), rights.isOn else {
            notice("Check the title, preview, travel notes and publishing confirmation.")
            return
        }
        run {
            try await self.store.perform("guide.submit", [
                "guide_key": .string(self.guideID), "destination": .string(place.id),
                "guide_title": .string(name), "guide_preview": .string(excerpt),
                "guide_body": .string(notes), "coin_price": priceValue
            ])
            if self.navigationController?.topViewController === self {
                self.navigationController?.popViewController(animated: true)
            }
        }
    }
}

@MainActor func chips(_ items: [String], selected: String, change: @escaping (String) -> Void) -> UIView {
    let scroll = UIScrollView()
    scroll.showsHorizontalScrollIndicator = false
    let stack = line(spacing: 8)
    for item in items {
        let button = action(item, filled: item == selected) { change(item) }
        stack.addArrangedSubview(button)
    }
    stack.translatesAutoresizingMaskIntoConstraints = false
    scroll.addSubview(stack)
    NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor), stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
        stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor), stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
        stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor), scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 50)
    ])
    return scroll
}

private enum GuideAccessError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

@MainActor
private func destinationGuideOffer(_ placeID: String, store: TravelStore, guideID: String? = nil) -> Record? {
    let reported = Set(store.rows("reports").filter { $0.string("target_kind") == "guide" }.map { $0.string("target_id") })
    let offers = store.guideOffers.filter {
        $0.string("place_id") == placeID && $0.string("status") == "published" &&
        !reported.contains($0.string("guide_id")) &&
        ($0.string("author_id").isEmpty || !isBlocked($0.string("author_id"), store: store))
    }.sorted { $0.string("guide_id") < $1.string("guide_id") }
    if let guideID { return offers.first { $0.string("guide_id") == guideID } }
    return offers.first { $0.string("author_id").isEmpty && !$0.bool("retained_community") } ?? offers.first
}

@MainActor
func destinationGuideCover(_ place: Record, store: TravelStore, height: CGFloat, offer: Record? = nil, showsWorkCaption: Bool = false, onOpen: @escaping () -> Void) -> UIView {
    let cover = UIButton(type: .custom)
    let photo = remoteImage(place.string("photo_path"), store: store, height: height)
    photo.isUserInteractionEnabled = false
    photo.translatesAutoresizingMaskIntoConstraints = false
    cover.addSubview(photo)
    NSLayoutConstraint.activate([
        photo.leadingAnchor.constraint(equalTo: cover.leadingAnchor),
        photo.trailingAnchor.constraint(equalTo: cover.trailingAnchor),
        photo.topAnchor.constraint(equalTo: cover.topAnchor),
        photo.bottomAnchor.constraint(equalTo: cover.bottomAnchor)
    ])
    cover.layer.cornerRadius = 20
    cover.clipsToBounds = true
    if showsWorkCaption {
        let selectedOffer = offer ?? destinationGuideOffer(place.id, store: store)
        attachWorkCaption(to: cover, location: place.string("name"),
                          likes: selectedOffer.flatMap { store.contentLikeCount(kind: "guides", id: $0.string("guide_id")) })
    }
    cover.accessibilityLabel = "Open guide for " + place.string("name")
    cover.addAction(UIAction { _ in onOpen() }, for: .touchUpInside)
    if let offer = offer ?? destinationGuideOffer(place.id, store: store), offer.int("price_coins") > 0 {
        let label = (showsWorkCaption ? "" : "Paid · ") + "\(offer.int("price_coins")) coins" + (store.payments.hasGuideAccess(to: offer) ? " · Unlocked" : "")
        let badge = line([], spacing: 5)
        let icon = UIImageView(image: UIImage(named: "icon-wallet"))
        icon.contentMode = .scaleAspectFit
        icon.widthAnchor.constraint(equalToConstant: 22).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 22).isActive = true
        badge.addArrangedSubview(icon)
        badge.addArrangedSubview(text(label, showsWorkCaption ? 11 : 14, color: Palette.ink))
        badge.isLayoutMarginsRelativeArrangement = true
        badge.directionalLayoutMargins = .init(top: 6, leading: 10, bottom: 6, trailing: 10)
        badge.backgroundColor = Palette.cream
        badge.layer.cornerRadius = 12
        badge.isUserInteractionEnabled = false
        badge.translatesAutoresizingMaskIntoConstraints = false
        cover.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.topAnchor.constraint(equalTo: cover.topAnchor, constant: 10),
            badge.trailingAnchor.constraint(equalTo: cover.trailingAnchor, constant: -10),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: cover.leadingAnchor, constant: 10)
        ])
        cover.accessibilityValue = label
    }
    return cover
}

@MainActor
extension TravelNoticeScreen {
    func openPlaceGuide(_ placeID: String, store: TravelStore, guideID: String? = nil,
                        onUnlocked: (() -> Void)? = nil) {
        guard presentedViewController == nil else { return }
        if !store.isAuthenticated {
            openPublicPlaceGuide(placeID, store: store, guideID: guideID, onUnlocked: onUnlocked)
            return
        }
        let accountID = store.userID
        let showGuide: (Record) -> Void = { [weak self] offer in
            guard let self, store.isAuthenticated, store.userID == accountID,
                  self.navigationController?.topViewController === self else { return }
            if let onUnlocked { onUnlocked() }
            else {
                self.navigationController?.pushViewController(
                    PlaceController(store: store, placeID: placeID, preferredGuideID: offer.string("guide_id")), animated: true)
            }
        }
        performGuideRequest(store: store) {
            try await store.refreshCoinState()
            guard store.isAuthenticated, store.userID == accountID,
                  self.navigationController?.topViewController === self else { return }
            guard store.visiblePlaces.contains(where: { $0.id == placeID }),
                  let offer = destinationGuideOffer(placeID, store: store, guideID: guideID) else {
                throw GuideAccessError.message("This guide is unavailable.")
            }
            guard let price = offer.nonnegativeCount("price_coins") else {
                throw GuideAccessError.message("The guide price is unavailable. Please try again.")
            }
            if store.payments.hasGuideAccess(to: offer) {
                try await store.refresh()
                showGuide(offer)
                return
            }
            guard let balance = store.payments.walletBalance else {
                throw GuideAccessError.message("Your coin balance could not be loaded. Please try again.")
            }
            let message = "\(offer.string("title"))\n\nPrice: \(price) coins\nYour balance: \(balance) coins\n\nConfirm payment to unlock this guide."
            let dialog = TravelDialogController(title: "Confirm payment", message: message, choices: [
                ("Cancel", false, {}),
                ("Pay \(price) coins", false, { [weak self] in
                    guard let self, store.isAuthenticated, store.userID == accountID else { return }
                    self.performGuideRequest(store: store) {
                        try await store.payments.unlockGuide(offer.string("guide_id"), expectedPrice: price)
                        guard store.isAuthenticated, store.userID == accountID,
                              self.navigationController?.topViewController === self,
                              self.presentedViewController == nil else { return }
                        let success = TravelDialogController(
                            title: "Payment successful",
                            message: "\(offer.string("title"))\n\nYour guide is unlocked and ready to read.",
                            choices: [("Open guide", false, { showGuide(offer) })])
                        self.present(success, animated: true)
                    }
                })
            ])
            self.present(dialog, animated: true)
        }
    }

    private func openPublicPlaceGuide(_ placeID: String, store: TravelStore, guideID: String?,
                                      onUnlocked: (() -> Void)?) {
        let selected = destinationGuideOffer(placeID, store: store, guideID: guideID)
        let selectedID = guideID ?? selected?.string("guide_id")

        func requestSignIn(for paidID: String) {
            _ = requireAccount(store: store, message: "Sign in to read a guide you own or unlock it with coins.") { [weak self] in
                self?.openPlaceGuide(placeID, store: store, guideID: paidID, onUnlocked: onUnlocked)
            }
        }

        if let selected, let price = selected.nonnegativeCount("price_coins"), price > 0 {
            requestSignIn(for: selected.string("guide_id"))
            return
        }
        // Recheck a free or unpriced card before opening it. Prices can change while browsing.
        performGuideRequest(store: store) {
            try await store.refresh()
            guard !store.isAuthenticated, self.navigationController?.topViewController === self,
                  self.presentedViewController == nil else { return }
            guard store.visiblePlaces.contains(where: { $0.id == placeID }) else {
                throw GuideAccessError.message("This destination is unavailable.")
            }
            let offer = destinationGuideOffer(placeID, store: store, guideID: selectedID)
            guard selectedID == nil || offer != nil else { throw GuideAccessError.message("This guide is unavailable.") }
            if let offer {
                guard let price = offer.nonnegativeCount("price_coins") else {
                    throw GuideAccessError.message("The guide price is unavailable. Please try again.")
                }
                if price > 0 {
                    requestSignIn(for: offer.string("guide_id"))
                    return
                }
            }
            if let onUnlocked { onUnlocked() }
            else {
                self.navigationController?.pushViewController(
                    PlaceController(store: store, placeID: placeID, preferredGuideID: offer?.string("guide_id")), animated: true)
            }
        }
    }

    private func performGuideRequest(store: TravelStore, _ operation: @escaping () async throws -> Void) {
        guard view.isUserInteractionEnabled else { return }
        view.isUserInteractionEnabled = false
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = Palette.teal
        spinner.accessibilityLabel = "Loading guide"
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])
        spinner.startAnimating()
        Task {
            defer {
                spinner.removeFromSuperview()
                self.view.isUserInteractionEnabled = true
            }
            do { try await operation() }
            catch is CancellationError { }
            catch GuidePurchaseFailure.insufficientCoins(let balance, let price) {
                guard self.navigationController?.topViewController === self else { return }
                let message = "Your balance is \(balance) coins. This guide costs \(price) coins. Add \(max(0, price - balance)) more coins to continue."
                self.notice(message, title: "Insufficient coins", recovery: ("Buy coins", { [weak self] in
                    self?.navigationController?.pushViewController(WalletController(store: store), animated: true)
                }))
            }
            catch {
                guard self.navigationController?.topViewController === self else { return }
                self.notice(error.localizedDescription)
            }
        }
    }
}

@MainActor
func guidePublisherID(place: Record, offer: Record?, store: TravelStore) -> String? {
    let listing = offer ?? destinationGuideOffer(place.id, store: store)
    if listing?.bool("retained_community") == true { return nil }
    if let author = listing?.string("author_id"), !author.isEmpty { return author }
    let name = place.string("region") == "Europe" ? "European Field Notes" : "North American Field Notes"
    return store.rows("profiles").first { $0.bool("is_editorial") && $0.string("display_name") == name }?.id
}

@MainActor
func destinationGuideCard(_ views: [UIView], onOpen: @escaping () -> Void) -> UIView {
    TappableGuideCard(views: views, onOpen: onOpen)
}

private final class TappableGuideCard: UIView, UIGestureRecognizerDelegate {
    private let onOpen: () -> Void

    init(views: [UIView], onOpen: @escaping () -> Void) {
        self.onOpen = onOpen
        super.init(frame: .zero)
        let body = card(views)
        body.translatesAutoresizingMaskIntoConstraints = false
        addSubview(body)
        NSLayoutConstraint.activate([
            body.leadingAnchor.constraint(equalTo: leadingAnchor),
            body.trailingAnchor.constraint(equalTo: trailingAnchor),
            body.topAnchor.constraint(equalTo: topAnchor),
            body.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        let tap = UITapGestureRecognizer(target: self, action: #selector(openGuide))
        tap.delegate = self
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func openGuide() { onOpen() }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        var target = touch.view
        while let view = target, view !== self {
            if view is UIControl || view is UITextView { return false }
            target = view.superview
        }
        return true
    }
}
