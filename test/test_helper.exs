Code.require_file("support/rich_markup.exs", __DIR__)
Code.require_file("support/admin_telegram.exs", __DIR__)
# Tests check failure paths, so the code logs warnings and errors. Show the logs
# only for failed tests.
ExUnit.start(assert_receive_timeout: 5_000, capture_log: true)
