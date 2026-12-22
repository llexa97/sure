module Family::GocardlessConnectable
  extend ActiveSupport::Concern

  included do
    has_many :gocardless_items, dependent: :destroy
  end

  def can_connect_gocardless?
    Provider::GocardlessAdapter.configured?
  end

  def create_gocardless_item!(institution:, country_code:, requisition:, reference: nil, access_valid_for_days: 90)
    gocardless_items.create!(
      name: institution[:name].presence || "GoCardless Connection",
      country_code: country_code,
      institution_id: institution[:id],
      institution_name: institution[:name],
      institution_logo: institution[:logo],
      agreement_id: requisition[:agreement],
      requisition_id: requisition[:id],
      reference: reference || requisition[:reference],
      raw_institution_payload: institution,
      raw_payload: requisition,
      access_expires_at: access_valid_for_days.days.from_now
    )
  end
end
