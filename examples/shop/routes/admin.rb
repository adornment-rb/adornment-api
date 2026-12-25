# frozen_string_literal: true

module Shop
  # Every operation here runs RequireAdmin first (`dependencies:`, its value discarded) and
  # documents its errors (`raises:`), without repeating them on each.
  class AdminEndpoint
    include Adornment::API::Endpoint[prefix: "/admin", tags: ["Admin"], dependencies: [RequireAdmin],
                                     raises: [UnauthorizedError, ForbiddenError]]

    Put "/read-only"
    Operation summary: "Turn read-only mode on or off", description: "While on, writes answer 503."
    Output nil, status: 204, description: "Switched"
    Params enabled: Body[Boolean, embed: true, examples: [true]] # {"enabled": true}
    def read_only(enabled:)
      Store.instance.read_only = enabled
      nil
    end

    Get "/reports"
    Operation summary: "Reported items"
    Output [ReportResponse], description: "Every report, oldest first"
    Params reports: Dep[ReportRepository]
    def reports(reports:) = reports.all

    Get "/stats"
    Operation summary: "Shop statistics", id: "admin_stats", hidden: true # served, but not in OpenAPI
    Output StatsResponse
    Params users: Dep[UserRepository], items: Dep[ItemRepository], orders: Dep[OrderRepository]
    def stats(users:, items:, orders:)
      kept = orders.all.reject { |order| order.status == "cancelled" }
      { users: users.count, items: items.all.size, orders: kept.size, revenue: kept.sum(&:total).round(2) }
    end
  end
end
