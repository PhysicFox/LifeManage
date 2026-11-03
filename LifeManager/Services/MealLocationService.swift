import CoreLocation
import Combine

/// 只在用户点击时获取一次，不开启后台定位。
@MainActor
final class MealLocationService: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    struct Result {
        let name: String
        let latitude: Double
        let longitude: Double
    }
    @Published var result: Result?
    @Published var message: String?
    @Published var locating = false
    private let manager = CLLocationManager()
    private let geocoder = CLGeocoder()
    private var timeoutTask: Task<Void, Never>?
    private var revision = UUID()

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
    }
    func request() {
        cancel(); message = nil; result = nil; locating = true
        let token = revision
        timeoutTask = Task {
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, revision == token else { return }
            cancel(); message = "定位超时，可重试或手动填写食堂名称。"
        }
        switch manager.authorizationStatus {
        case .notDetermined: manager.requestWhenInUseAuthorization()
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        case .denied, .restricted: denied()
        @unknown default: denied()
        }
    }
    func cancel() {
        result = nil; revision = UUID(); timeoutTask?.cancel(); timeoutTask = nil
        manager.stopUpdatingLocation(); geocoder.cancelGeocode(); locating = false
    }
    private func denied() { cancel(); message = "未获定位权限，可手动填写；也可到系统设置 → MyDays 开启定位。" }
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard locating else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse: manager.requestLocation()
        case .denied, .restricted: denied()
        default: break
        }
    }
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard locating, let location = locations.last, location.horizontalAccuracy >= 0 else { return }
        manager.stopUpdatingLocation()
        let token = revision
        geocoder.reverseGeocodeLocation(location) { [weak self] places, _ in
            Task { @MainActor in
                guard let self, self.locating, self.revision == token else { return }
                let place = places?.first
                let name = place?.name ?? place?.thoroughfare ?? "附近用餐地点"
                self.result = Result(name: name, latitude: location.coordinate.latitude, longitude: location.coordinate.longitude)
                self.timeoutTask?.cancel(); self.locating = false
                self.message = "已获取附近位置，食堂名称请核对或手动修改（精度约 \(Int(location.horizontalAccuracy)) 米）。"
            }
        }
    }
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard locating else { return }; cancel()
        message = "暂时无法定位，可稍后重试或手动填写食堂名称。"
    }
}
