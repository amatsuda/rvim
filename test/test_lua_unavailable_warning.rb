# frozen_string_literal: true

require_relative 'test_helper'
require 'tmpdir'

# When the user has an init.lua but the Lua runtime can't load (missing
# rufus-lua gem / Lua dylib), the config is silently skipped — settings
# like clipboard=unnamedplus never apply. Editor.lua_config_warning
# surfaces that loudly at startup instead.
class TestLuaUnavailableWarning < Test::Unit::TestCase
  def setup
    @orig_xdg = ENV['XDG_CONFIG_HOME']
    @tmpdir = Dir.mktmpdir
    ENV['XDG_CONFIG_HOME'] = @tmpdir
  end

  def teardown
    ENV['XDG_CONFIG_HOME'] = @orig_xdg
    FileUtils.remove_entry(@tmpdir)
  end

  # Runtime memoizes its probe in @available / @unavailable_reason;
  # swap those for the duration of the block instead of redefining
  # methods (which trips method-redefinition warnings).
  def with_lua_availability(available, reason: nil)
    runtime = Rvim::Lua::Runtime
    runtime.available? # force the real probe so the ivars exist
    orig = [runtime.instance_variable_get(:@available), runtime.instance_variable_get(:@unavailable_reason)]
    runtime.instance_variable_set(:@available, available)
    runtime.instance_variable_set(:@unavailable_reason, reason)
    yield
  ensure
    runtime.instance_variable_set(:@available, orig[0])
    runtime.instance_variable_set(:@unavailable_reason, orig[1])
  end

  def write_init_lua
    dir = File.join(@tmpdir, 'rvim')
    FileUtils.mkdir_p(dir)
    File.write(File.join(dir, 'init.lua'), 'vim.opt.clipboard = "unnamedplus"')
  end

  def test_warns_when_init_lua_exists_but_lua_unavailable
    write_init_lua
    with_lua_availability(false, reason: 'rufus-lua gem not loadable') do
      warning = Rvim::Editor.lua_config_warning
      assert_not_nil warning
      assert_include warning, File.join(@tmpdir, 'rvim', 'init.lua')
      assert_include warning, 'rufus-lua gem not loadable'
    end
  end

  def test_no_warning_when_lua_available
    write_init_lua
    with_lua_availability(true) do
      assert_nil Rvim::Editor.lua_config_warning
    end
  end

  def test_no_warning_without_init_lua
    with_lua_availability(false, reason: 'whatever') do
      assert_nil Rvim::Editor.lua_config_warning
    end
  end
end
