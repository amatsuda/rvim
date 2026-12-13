# frozen_string_literal: true

require_relative 'test_helper'
require 'tmpdir'

class TestCrashResilience < Test::Unit::TestCase
  def setup
    @orig_state = ENV['XDG_STATE_HOME']
    @dir = Dir.mktmpdir
    ENV['XDG_STATE_HOME'] = @dir
    @editor = Rvim::Editor.new(Reline.core.config)
  end

  def teardown
    ENV['XDG_STATE_HOME'] = @orig_state
    FileUtils.remove_entry(@dir)
  end

  def boom
    raise ArgumentError, 'kaboom'
  rescue => e
    e
  end

  def test_report_internal_error_surfaces_and_logs
    @editor.instance_variable_set(:@waiting_proc, -> {})
    @editor.report_internal_error(boom)
    assert_match(/internal error: ArgumentError: kaboom/, @editor.status_message)
    assert_nil @editor.instance_variable_get(:@waiting_proc)
    assert(@editor.instance_variable_get(:@messages).any? { |m| m.include?('kaboom') })
    log = File.read(File.join(@dir, 'rvim', 'rvim.log'))
    assert_include log, 'ArgumentError: kaboom'
  end

  def test_emergency_save_writes_modified_buffers_elsewhere
    src = File.join(@dir, 'work.txt')
    File.write(src, "original\n")
    @editor.open(src)
    @editor.buffer_of_lines[0] = +'unsaved edit'
    @editor.modified = true
    paths = @editor.emergency_save
    assert_equal 1, paths.size
    assert_match(%r{/rvim/recover/work\.txt\.}, paths.first)
    assert_equal "unsaved edit\n", File.read(paths.first)
    assert_equal "original\n", File.read(src), 'never overwrites the original'
  end

  def test_emergency_save_skips_clean_buffers
    src = File.join(@dir, 'clean.txt')
    File.write(src, "x\n")
    @editor.open(src)
    assert_equal [], @editor.emergency_save
  end
end
