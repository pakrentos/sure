# frozen_string_literal: true

require "test_helper"

class OnchainWalletAccount::DefiProcessorTest < ActiveSupport::TestCase
  include OnchainTestHelper

  ADDRESS = "0xd8da6bf26964af9d7eed9e03e53415d37aa96045"

  setup do
    @item = create_onchain_wallet_item(family: families(:dylan_family))
    ExchangeRate.stubs(:find_or_fetch_rate).returns(stub(rate: 80.to_d))
    read("base_40acres" => 2000, "op_lyra2" => 50)

    snapshot = @item.chain_adapter(Onchain::Chains::DEFI).fetch_snapshot(ADDRESS)
    OnchainWalletItem::WalletLinker.new(@item, chain: Onchain::Chains::DEFI, address: ADDRESS)
      .link(snapshot: snapshot, selected_keys: [ "native" ])
    @row = @item.onchain_wallet_accounts.sole
    @row.update!(currency: "RUB")
    @account = @row.current_account
  end

  test "a holding per protocol and their sum as the balance" do
    sync

    assert_equal({ "DEFI:BASE_40ACRES" => 2000, "DEFI:OP_LYRA2" => 50 }, holdings_on(Date.current))
    assert_equal [ 164_000, 0, "RUB" ], [ @account.balance, @account.cash_balance, @account.currency ]
    assert Security.find_by!(ticker: "DEFI:BASE_40ACRES").offline?
    assert_equal "DeFi positions · 0xd8da…6045", @account.name
    assert_equal "op_lyra2 (Optimism)", Security.find_by!(ticker: "DEFI:OP_LYRA2").name
  end

  test "a new protocol appears by itself and one that was left goes to zero" do
    sync
    travel_to 1.day.from_now do
      read("base_40acres" => 2010, "eth_aave3" => 100)
      sync

      assert_equal({ "DEFI:BASE_40ACRES" => 2010, "DEFI:ETH_AAVE3" => 100, "DEFI:OP_LYRA2" => 0 }, holdings_on(Date.current))
      assert_equal 168_800, @account.balance
    end
    assert_equal({ "DEFI:BASE_40ACRES" => 2000, "DEFI:OP_LYRA2" => 50 }, holdings_on(Date.current), "yesterday stays as it was read")
  end

  test "a new protocol does not restart the account's chart" do
    sync
    first_day = Date.current
    travel_to 1.day.from_now do
      read("base_40acres" => 2010, "eth_aave3" => 100)
      sync

      assert_equal first_day, Balance::LinkedInvestmentSeriesNormalizer.supported_history_start_date(@account)
    end
  end

  test "dust is left out" do
    read("base_40acres" => 2000, "op_lyra2" => 0.4)
    sync

    assert_equal({ "DEFI:BASE_40ACRES" => 2000 }, holdings_on(Date.current))
  end

  test "a source that cannot answer leaves the last value alone" do
    sync
    Provider::Rabby.any_instance.stubs(:positions).raises(Provider::Rabby::ApiError, "down")

    assert_raises(Onchain::Chains::UnreachableError) { sync }
    assert_equal 164_000, @account.reload.balance
  end

  test "a missing exchange rate leaves the last value alone" do
    sync
    ExchangeRate.stubs(:find_or_fetch_rate).returns(nil)
    read("base_40acres" => 1)

    assert_difference("DebugLogEntry.count", 1) { sync }
    assert_equal 164_000, @account.balance
  end

  test "revalues when only the exchange rate moved" do
    sync
    assert_not @row.processor.revalue

    ExchangeRate.stubs(:find_or_fetch_rate).returns(stub(rate: 90.to_d))
    assert @row.reload.processor.revalue
    assert_equal 184_500, @account.reload.balance
  end

  private
    def read(positions)
      Provider::Rabby.any_instance.stubs(:positions).returns(
        positions.map { |id, usd| { id: id, name: id, chain: id.split("_").first, net_usd: usd.to_d } }
      )
    end

    def sync
      @item.import_latest_onchain_data
      @row.reload.processor.process
      @account.reload
    end

    def holdings_on(date)
      @account.holdings.where(date: date).includes(:security).to_h { |holding| [ holding.security.ticker, holding.qty ] }
    end
end
