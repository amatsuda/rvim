# frozen_string_literal: true

require_relative 'test_helper'

# :help cmdline-ranges — `.`, `$`, marks, /pat/, ?pat?, +N/-N offsets,
# and the `;` separator, on top of the plain N / N,M / % / '<,'> forms.
class TestExAddresses < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.config.editing_mode = :vi_command
  end

  def buf(*lines, line: 0)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, line)
    @editor.instance_variable_set(:@byte_pointer, 0)
  end

  def ex(str)
    Rvim::Command.execute(@editor, Rvim::Command.parse(str))
  end

  def lines = @editor.buffer_of_lines

  def test_dot_to_dollar
    buf('1', '2', '3', '4', '5', line: 1)
    ex(':.,$d')
    assert_equal %w[1], lines
  end

  def test_offsets
    buf('1', '2', '3', '4', '5', line: 2)
    ex(':.-1,.+1d')
    assert_equal %w[1 5], lines
  end

  def test_bare_offset_is_relative_to_current
    buf('1', '2', '3', '4', '5', line: 0)
    ex(':+1,+2d')
    assert_equal %w[1 4 5], lines
  end

  def test_dollar_alone
    buf('1', '2', '3')
    ex(':$d')
    assert_equal %w[1 2], lines
  end

  def test_dollar_minus
    buf('1', '2', '3', '4')
    ex(':$-1,$d')
    assert_equal %w[1 2], lines
  end

  def test_marks
    buf('1', '2', '3', '4', '5')
    @editor.instance_variable_get(:@marks).set('a', 1, 0)
    @editor.instance_variable_get(:@marks).set('b', 3, 0)
    ex(":'a,'bd")
    assert_equal %w[1 5], lines
  end

  def test_unset_mark_reports_and_does_nothing
    buf('1', '2', '3')
    ex(":'q,'qd")
    assert_equal %w[1 2 3], lines
    assert_match(/E20/, @editor.status_message.to_s)
  end

  def test_forward_search
    buf('a', 'foo', 'b', 'foo2', line: 1)
    ex(':/foo/d')
    assert_equal %w[a foo b], lines
  end

  def test_backward_search
    buf('foo', 'x', 'y', line: 2)
    ex(':?foo?d')
    assert_equal %w[x y], lines
  end

  def test_search_range
    buf('a', 'begin', 'x', 'end', 'z')
    ex(':/begin/,/end/d')
    assert_equal %w[a z], lines
  end

  def test_search_wraps
    buf('target', 'a', 'b', line: 2)
    ex(':/target/d')
    assert_equal %w[a b], lines
  end

  def test_search_not_found
    buf('a', 'b')
    ex(':/zzz/d')
    assert_equal %w[a b], lines
    assert_match(/E486/, @editor.status_message.to_s)
  end

  def test_semicolon_moves_cursor_for_second_address
    buf('1', '2', '3', '4', '5')
    ex(':2;+1d')
    assert_equal %w[1 4 5], lines
  end

  def test_backwards_range_is_swapped
    buf('1', '2', '3', '4')
    ex(':3,2d')
    assert_equal %w[1 4], lines
  end

  def test_goto_dollar
    buf('1', '2', '3')
    ex(':$')
    assert_equal 2, @editor.line_index
  end

  def test_goto_relative
    buf('1', '2', '3', '4')
    ex(':.+2')
    assert_equal 2, @editor.line_index
  end

  def test_goto_search
    buf('a', 'b', 'needle', 'c')
    ex(':/needle/')
    assert_equal 2, @editor.line_index
  end

  def test_substitute_with_dot_range
    buf('a', 'a', 'a', line: 1)
    ex(':.,$s/a/b/')
    assert_equal %w[a b b], lines
  end

  def test_move_to_dollar
    buf('1', '2', '3')
    ex(':m $')
    assert_equal %w[2 3 1], lines
  end

  def test_move_to_zero
    buf('1', '2', '3', line: 2)
    ex(':m0')
    assert_equal %w[3 1 2], lines
  end

  def test_copy_to_dollar_without_space
    buf('1', '2')
    ex(':t$')
    assert_equal %w[1 2 1], lines
  end

  def test_move_relative
    buf('1', '2', '3', '4', line: 3)
    ex(':m-3')
    assert_equal %w[1 4 2 3], lines
  end

  def test_user_command_line1_line2_with_whole_range
    buf('1', '2', '3')
    got = nil
    @editor.user_commands["Grab"] = Rvim::Command::UserCommand.new(name: "Grab", callback: ->(opts) { got = opts })
    ex(':%Grab')
    assert_equal [1, 3, 2], [got['line1'], got['line2'], got['range']]
  end

  def test_legacy_parse_forms_unchanged
    assert_equal [5, 10], Rvim::Command.parse(':5,10d').range
    assert_equal :whole, Rvim::Command.parse(':%d').range
    assert_equal :visual, Rvim::Command.parse(":'<,'>d").range
    assert_equal :goto, Rvim::Command.parse(':12').verb
  end
end
