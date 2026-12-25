import SwiftUI
import WidgetKit

@main
struct HKCarDashWidgets: WidgetBundle {
    var body: some Widget {
        // Driving
        TollWidget()
        JourneyWidget()
        FuelWidget()
        // City (zero-config)
        WeatherWidget()
        AQHIWidget()
        FinanceWidget()
        CityWidget()
        // Personalized (pick a saved favorite)
        TransitWidget()
        CarparkWidget()
        // New HK open-data sources
        TrafficNewsWidget()
        SushiroWidget()
        AstronomyWidget()
        LightningWidget()
    }
}
