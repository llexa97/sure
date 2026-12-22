require "test_helper"

class GocardlessItemsControllerTest < ActionDispatch::IntegrationTest
  setup do
    ensure_tailwind_build
    sign_in users(:family_admin)

    @item = families(:dylan_family).gocardless_items.create!(
      name: "Test Bank",
      institution_id: "TEST_BANK",
      institution_name: "Test Bank",
      requisition_id: "old-requisition",
      agreement_id: "old-agreement",
      reference: SecureRandom.uuid,
      status: :requires_update
    )
    @provider_account = @item.gocardless_accounts.create!(account_id: "acc-1", name: "Checking", currency: "EUR")
    @provider = Provider::Gocardless.new(secret_id: "id", secret_key: "key")
    Provider::GocardlessAdapter.stubs(:build_provider).returns(@provider)
  end

  test "create stores the new connection and redirects to the bank" do
    @provider.stubs(:get_institution).with("OTHER_BANK").returns(id: "OTHER_BANK", name: "Other Bank", max_access_valid_for_days: "180")
    @provider.expects(:init_session).returns(id: "created-requisition", agreement: "created-agreement", link: "https://ob.gocardless.com/created")

    assert_difference "GocardlessItem.count", 1 do
      post gocardless_items_url, params: { country: "fr", institution_id: "OTHER_BANK" }
    end

    assert_redirected_to "https://ob.gocardless.com/created"
    item = GocardlessItem.find_by!(institution_id: "OTHER_BANK")
    assert_equal "FR", item.country_code
    assert_equal 180.days.from_now.to_date, item.access_expires_at.to_date
  end

  test "reconnect renews the requisition on the same item and keeps accounts linked" do
    link_account
    old_reference = @item.reference
    stub_institution
    session_args = nil
    @provider.expects(:init_session).with { |**args| session_args = args }.returns(new_requisition)

    assert_no_difference [ "GocardlessItem.count", "GocardlessAccount.count", "AccountProvider.count" ] do
      post reconnect_gocardless_item_url(@item)
    end

    assert_redirected_to "https://ob.gocardless.com/renewed"
    @item.reload
    assert_equal "new-requisition", @item.requisition_id
    assert_equal "new-agreement", @item.agreement_id
    assert_not_equal old_reference, @item.reference
    assert_equal @item.reference, session_args[:reference]
    assert_equal callback_gocardless_items_url(ref: @item.reference), session_args[:redirect_url]
    assert_equal 180.days.from_now.to_date, @item.access_expires_at.to_date
    assert_predicate @item, :requires_update?
  end

  test "reconnect falls back to 90 days when the bank refuses a longer consent" do
    stub_institution
    @provider.stubs(:init_session)
      .raises(Provider::Gocardless::GocardlessError.new("refused", :invalid_input))
      .then.returns(new_requisition)

    post reconnect_gocardless_item_url(@item)

    assert_equal 90.days.from_now.to_date, @item.reload.access_expires_at.to_date
  end

  test "reconnect leaves the item untouched when GoCardless fails" do
    @provider.stubs(:get_institution).raises(Provider::Gocardless::GocardlessError.new("down", :service_unavailable))

    post reconnect_gocardless_item_url(@item)

    assert_redirected_to accounts_path
    assert_match "down", flash[:alert]
    assert_equal "old-requisition", @item.reload.requisition_id
  end

  test "reconnect does not replace a working requisition" do
    @item.good!
    @provider.expects(:init_session).never

    post reconnect_gocardless_item_url(@item)

    assert_redirected_to accounts_path
  end

  test "reconnect cannot reach another family's item" do
    other = families(:empty).gocardless_items.create!(name: "Other", institution_id: "X", requisition_id: "other", status: :requires_update)
    @provider.expects(:init_session).never

    post reconnect_gocardless_item_url(other)

    assert_response :not_found
  end

  test "callback after a reconnect syncs once and returns to the accounts page" do
    link_account
    GocardlessItem.any_instance.expects(:import_latest_gocardless_data).never

    assert_difference -> { @item.syncs.count }, 1 do
      get callback_gocardless_items_url, params: { ref: @item.reference }
    end

    assert_redirected_to accounts_path
  end

  test "callback for a first connection goes to account setup" do
    GocardlessItem.any_instance.expects(:import_latest_gocardless_data).returns(success: true)

    get callback_gocardless_items_url, params: { ref: @item.reference }

    assert_redirected_to setup_accounts_gocardless_item_path(@item)
  end

  test "callback tolerates a query string appended to the reference" do
    link_account

    get callback_gocardless_items_url, params: { ref: "#{@item.reference}?ref=#{@item.reference}" }

    assert_equal I18n.t("gocardless_items.callback.reconnected"), flash[:notice]
  end

  test "callback does not sync when the user cancelled at the bank" do
    link_account
    @item.good!

    assert_no_difference "Sync.count" do
      get callback_gocardless_items_url, params: { ref: @item.reference, error: "UserCancelledSession" }
    end

    assert_redirected_to accounts_path
    assert_equal I18n.t("gocardless_items.callback.cancelled"), flash[:alert]
    assert_predicate @item.reload, :requires_update?
  end

  test "callback with a stale reference does not touch another connection" do
    GocardlessItem.any_instance.expects(:import_latest_gocardless_data).never

    assert_no_difference "Sync.count" do
      get callback_gocardless_items_url, params: { ref: SecureRandom.uuid }
    end

    assert_equal I18n.t("gocardless_items.callback.not_found"), flash[:alert]
  end

  test "accounts page offers reconnection only when the consent needs renewing" do
    link_account

    get accounts_url
    assert_response :success
    assert_select "##{ActionView::RecordIdentifier.dom_id(@item)}" do
      assert_select "form[action=?][data-turbo=false] button[aria-label=?]", reconnect_gocardless_item_path(@item), I18n.t("gocardless_items.gocardless_item.reconnect")
      assert_select "p.text-warning", text: I18n.t("gocardless_items.gocardless_item.reconnect_required")
      assert_select "a[href=?]", setup_accounts_gocardless_item_path(@item), count: 0
    end

    @item.good!
    @item.gocardless_accounts.create!(account_id: "acc-2", name: "Savings", currency: "EUR")

    get accounts_url
    assert_select "form[action=?]", reconnect_gocardless_item_path(@item), count: 0
    assert_select "a[href=?]", setup_accounts_gocardless_item_path(@item), count: 1
  end

  private
    def link_account
      AccountProvider.create!(account: accounts(:depository), provider: @provider_account)
    end

    def stub_institution
      @provider.stubs(:get_institution).with("TEST_BANK").returns(id: "TEST_BANK", name: "Test Bank", max_access_valid_for_days: "180")
    end

    def new_requisition
      { id: "new-requisition", agreement: "new-agreement", link: "https://ob.gocardless.com/renewed", status: "CR" }
    end
end
