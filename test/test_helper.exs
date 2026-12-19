Code.require_file("support/rich_markup.exs", __DIR__)
Code.require_file("support/admin_telegram.exs", __DIR__)
ExUnit.start(assert_receive_timeout: 5_000)
