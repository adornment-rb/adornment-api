# frozen_string_literal: true

module Shop
  class ReportRepository
    def initialize
      @store = Store.instance
    end

    # @return [Array<Report>] oldest first
    def all = @store.reports.values

    def create(item:, reason:, note:)
      @store.synchronize do
        id = @store.next_id(:reports)
        @store.reports[id] = Report.new(id: id, item_id: item.id, reason: reason, note: note, created_at: Time.now.utc)
      end
    end
  end
end
