# frozen_string_literal: true

require_relative 'test_helper'

# Tabs are drawn as 'tabstop' cells but are a single byte in the buffer, so
# the cursor used to be drawn (tabstop - 1) cells left of the char it was on:
# `x` with the block on "m" of "\tremote" deleted the "o".
class TestCursorColumnTabs < Test::Unit::TestCase
  LINE = "\tremote = origin"

  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:tabstop, 2)
    @screen = Rvim::Screen.new(@editor)
  end

  def position(line, byte, width: 40, wrap: true)
    buf = Rvim::Buffer.new(1)
    buf.lines = [+line]
    win = Rvim::Window.new(buf)
    @editor.instance_variable_set(:@buffer_of_lines, buf.lines)
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, byte)
    @screen.send(:cursor_display_position, win, width, wrap)
  end

  def test_cursor_is_drawn_on_the_char_it_points_at
    rendered = @screen.send(:render_line, LINE)
    [true, false].each do |wrap|
      (1...LINE.bytesize).each do |byte|
        _, col = position(LINE, byte, wrap: wrap)
        assert_equal LINE[byte], rendered[col], "byte #{byte}, wrap #{wrap}"
      end
    end
  end

  def test_cursor_on_the_tab_itself
    @editor.config.editing_mode = :vi_command
    assert_equal [0, 1], position(LINE, 0)
    @editor.settings.set(:list, true)
    assert_equal [0, 0], position(LINE, 0)
    @editor.settings.set(:list, false)
    @editor.config.editing_mode = :vi_insert
    assert_equal [0, 0], position(LINE, 0)
  end

  def test_moving_down_from_a_tab
    @editor.config.editing_mode = :vi_command
    @editor.settings.set(:tabstop, 8)
    position("a\tb", 1)
    @editor.buffer_of_lines << +'cdefghijklmn'
    @editor.feed_key('j')
    assert_equal 7, @editor.byte_pointer
  end

  def test_default_tabstop
    @editor.settings.set(:tabstop, 8)
    assert_equal [0, 10], position(LINE, 3)
  end

  def test_with_list
    @editor.settings.set(:list, true)
    assert_equal [0, 4], position(LINE, 3)
  end

  def test_tab_followed_by_wide_chars
    assert_equal [0, 4], position("\tあい", 4)
  end

  def test_wrapped_line
    # Rendered as "  abcd" / "efgh"
    assert_equal [0, 5], position("\tabcdefgh", 4, width: 6)
    assert_equal [1, 0], position("\tabcdefgh", 5, width: 6)
    assert_equal [1, 3], position("\tabcdefgh", 8, width: 6)
  end

  def test_wrapped_wide_chars_leaving_a_gap
    # Width 5 fits two wide chars, leaving one blank cell at the edge
    assert_equal [1, 0], position('あいうえ', 6, width: 5)
    assert_equal [1, 2], position('あいうえ', 9, width: 5)
  end

  def test_end_of_line
    assert_equal [0, 17], position(LINE, LINE.bytesize)
  end
end
