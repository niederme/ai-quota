import WidgetKit
import SwiftUI

@main
struct AIQuotaWidgetBundle: WidgetBundle {
    var body: some Widget {
        AIQuotaSmallWidget()
        AIQuotaMediumWidget()
        AIQuotaAccountsWidget()
        AIQuotaAccountsRowsWidget()
    }
}
