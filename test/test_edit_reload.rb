# frozen_string_literal: true

require_relative 'test_helper'
require 'tmpdir'

# :e and :e! on the current file. Expected values were taken from NeoVim.
class TestEditReload < Test::Unit::TestCase
  def setup
    @dir = Dir.mktmpdir
    @path = File.join(@dir, 'a.txt')
    File.write(@path, "abc\ndef\nghi\n")
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
    @editor.open(@path)
    @editor.config.editing_mode = :vi_command
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def type(keys)
    keys.each_char { |ch| @editor.feed_key(ch) }
    @editor.buffer_of_lines.join('|')
  end

  def test_bang_discards_changes
    assert_equal 'abc|def|ghi', type("x:e!\r")
    assert_equal false, @editor.modified
    assert_nil @editor.status_message
  end

  def test_keeps_the_cursor
    type("jlx:e!\r")
    assert_equal [1, 1], [@editor.line_index, @editor.byte_pointer]
  end

  def test_can_be_undone
    assert_equal 'bc|def|ghi', type("x:e!\ru")
    assert_equal true, @editor.modified
    assert_equal 'abc|def|ghi', type("\x12")
    assert_equal false, @editor.modified
  end

  def test_after_deleting_everything
    assert_equal 'abc|def|ghi', type("dG:e!\r")
  end

  def test_refuses_to_discard_changes_without_bang
    assert_equal 'bc|def|ghi', type("x:e\r")
    assert_match(/E37/, @editor.status_message)
  end

  def test_reads_changes_made_by_another_program
    File.write(@path, "あ\n")
    type('jjll')
    assert_equal 'あ', type(":e\r")
    assert_equal [0, 0], [@editor.line_index, @editor.byte_pointer]
  end

  def test_with_the_name_of_the_current_file
    assert_equal 'abc|def|ghi', type("x:e! #{@path}\r")
  end

  def test_another_file_is_opened
    other = File.join(@dir, 'b.txt')
    File.write(other, "other\n")
    assert_equal 'other', type("x:e #{other}\r")
    assert_equal 'bc|def|ghi', type(":e #{@path}\r")
  end

  def test_missing_file_keeps_the_text
    File.delete(@path)
    assert_equal 'bc|def|ghi', type("x:e!\r")
    assert_match(/E484/, @editor.status_message)
  end

  def test_no_file_name
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.config.editing_mode = :vi_command
    type(":e!\r")
    assert_match(/E32/, @editor.status_message)
  end
end
