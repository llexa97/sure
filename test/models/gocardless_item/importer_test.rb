require "test_helper"

class GocardlessItem::ImporterTest < ActiveSupport::TestCase
  IBAN = "FR7600000000000000000000001".freeze

  setup do
    @item = families(:dylan_family).gocardless_items.create!(
      name: "Test Bank", institution_id: "TEST_BANK", requisition_id: "requisition", status: :requires_update
    )
    @linked = @item.gocardless_accounts.create!(account_id: "old-eur", name: "Checking", iban: IBAN, currency: "EUR")
    AccountProvider.create!(account: accounts(:depository), provider: @linked)
  end

  test "keeps the same account and marks the item good when the id is unchanged" do
    assert_no_difference "GocardlessAccount.count" do
      assert import("old-eur" => "EUR")[:success]
    end

    assert_predicate @item.reload, :good?
    assert_equal accounts(:depository), @linked.reload.account
  end

  test "moves the existing link to the new id when a renewed consent changes it" do
    assert_no_difference [ "GocardlessAccount.count", "AccountProvider.count" ] do
      assert import("new-eur" => "EUR")[:success]
    end

    assert_equal "new-eur", @linked.reload.account_id
    assert_equal accounts(:depository), @linked.account
  end

  test "tells apart accounts sharing an IBAN by currency" do
    usd = @item.gocardless_accounts.create!(account_id: "old-usd", name: "Dollars", iban: IBAN, currency: "USD")

    assert_no_difference "GocardlessAccount.count" do
      import("new-usd" => "USD", "new-eur" => "EUR")
    end

    assert_equal "new-eur", @linked.reload.account_id
    assert_equal "new-usd", usd.reload.account_id
  end

  test "does not guess when several accounts could match" do
    @item.gocardless_accounts.create!(account_id: "old-space", name: "Space", iban: IBAN, currency: "EUR")

    assert_difference "GocardlessAccount.count", 1 do
      import("new-eur" => "EUR")
    end

    assert_equal "old-eur", @linked.reload.account_id
  end

  test "does not take over an account the requisition still exposes" do
    assert_difference "GocardlessAccount.count", 1 do
      import("new-eur" => "EUR", "old-eur" => "EUR")
    end

    assert_equal "old-eur", @linked.reload.account_id
  end

  test "keeps requires_update while the bank has not approved the requisition" do
    provider = mock
    provider.stubs(:get_requisition).returns(status: "CR", accounts: [])

    result = GocardlessItem::Importer.new(@item, gocardless_provider: provider).import

    assert_not result[:success]
    assert_predicate @item.reload, :requires_update?
  end

  private
    def import(currencies_by_id)
      provider = mock
      provider.stubs(:get_requisition).returns(status: "LN", accounts: currencies_by_id.keys)
      provider.stubs(:get_account_transactions).returns(transactions: { booked: [], pending: [] })
      currencies_by_id.each do |id, currency|
        provider.stubs(:get_account_metadata).with(id).returns(id: id, iban: IBAN)
        provider.stubs(:get_account_details).with(id).returns(account: { iban: IBAN, currency: currency })
        provider.stubs(:get_account_balances).with(id).returns(balances: [])
      end

      GocardlessItem::Importer.new(@item, gocardless_provider: provider).import
    end
end
