# frozen_string_literal: true

require_relative 'test_helper'

# A tab reaches to the next multiple of 'tabstop', whatever is before it.
class TestTabStops < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
    @editor.settings.set(:tabstop, 4)
    @screen = Rvim::Screen.new(@editor)
  end

  def open_lines(*lines)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, 0)
    @editor.config.editing_mode = :vi_command
  end

  def type(keys)
    keys.each_char do |ch|
      @editor.update(Reline::Key.new(ch, @editor.send(:synthesize_key, ch).method_symbol, false))
    end
    [@editor.line_index, @editor.byte_pointer]
  end

  def rendered(line)
    @screen.send(:render_line, line)
  end

  def test_drawing
    assert_equal '    a', rendered("\ta")
    assert_equal 'a   b', rendered("a\tb")
    assert_equal 'abcd    e', rendered("abcd\te")
    assert_equal 'あ  b', rendered("あ\tb")
    assert_equal 'a   b       c', rendered("a\tb\t\tc")
  end

  def test_drawing_with_list
    @editor.settings.set(:list, true)
    @editor.settings.set(:listchars, 'tab:>-')
    assert_equal 'a>--b', rendered("a\tb")
    assert_equal 'abc>d', rendered("abc\td")
  end

  def test_cursor_column
    line = "ab\tcd\te"
    assert_equal 4, @screen.send(:display_column, line, 3)
    assert_equal 8, @screen.send(:display_column, line, 6)
  end

  def test_highlight_position
    assert_equal 4, @screen.send(:rendered_byte_offset, "ab\tcd", 3)
  end

  # Taken from NeoVim, with its default 'tabstop'.
  def test_j_and_k_keep_the_screen_column
    @editor.settings.set(:tabstop, 8)
    open_lines("ab\tcd", 'abcdefghijkl')
    assert_equal [1, 8], type('lllj')
    assert_equal [0, 3], type('k')
    open_lines("ab\tcd", 'abcdefghijkl')
    assert_equal [0, 2], type('jllllk')
    open_lines("abc\tx", 'abcdefghijk', "abc\tx")
    assert_equal [2, 4], type('lllljj')
  end

  def test_gj_and_gk_keep_the_screen_column
    window = Rvim::Window.new(Rvim::Buffer.new(1))
    @editor.instance_variable_set(:@screen, @screen)
    @editor.instance_variable_set(:@current_window, window)
    @screen.define_singleton_method(:content_width_for) { |_win| 10 }

    open_lines("ab\tcd", 'abcdefgh')
    assert_equal [1, 4], type('lllgj')
    assert_equal [0, 3], type('gk')
    # Drawn as "a   bcdefg" and "hijk"
    open_lines("a\tbcdefghijk", 'x')
    assert_equal [0, 11], type('lgj') # from the last column of the tab
  end
end
