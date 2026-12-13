# frozen_string_literal: true

require_relative 'test_helper'

# :[range]g[lobal][!]/{pattern}/[cmd]  and  :v[global]/{pattern}/[cmd]
class TestGlobalCommand < Test::Unit::TestCase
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

  def test_parse
    p = Rvim::Command.parse(':g/foo/d')
    assert_equal :global, p.verb
    assert_equal 'd', p.arg
    assert_false p.bang
    assert_true Rvim::Command.parse(':v/foo/d').bang
    assert_true Rvim::Command.parse(':g!/foo/d').bang
    assert_equal :global, Rvim::Command.parse(':global/foo/d').verb
    assert_equal :vsp, Rvim::Command.parse(':vsp').verb
  end

  def test_delete_matching
    buf('keep', 'drop 1', 'keep 2', 'drop 2')
    ex(':g/drop/d')
    assert_equal ['keep', 'keep 2'], lines
  end

  def test_delete_adjacent_matches
    buf('x', 'x', 'x', 'y')
    ex(':g/x/d')
    assert_equal %w[y], lines
  end

  def test_vglobal_deletes_non_matching
    buf('keep', 'drop', 'keep 2')
    ex(':v/keep/d')
    assert_equal ['keep', 'keep 2'], lines
  end

  def test_bang_inverts
    buf('keep', 'drop')
    ex(':g!/keep/d')
    assert_equal ['keep'], lines
  end

  def test_other_delimiter
    buf('a/b', 'c')
    ex(':g#a/b#d')
    assert_equal ['c'], lines
  end

  def test_substitute_on_matching_lines
    buf('foo 1', 'bar foo', 'foo 3')
    ex(':g/^foo/s/foo/X/')
    assert_equal ['X 1', 'bar foo', 'X 3'], lines
  end

  def test_relative_address_in_command
    buf('hdr', 'body', 'hdr', 'body', 'tail')
    ex(':g/hdr/+1d')
    assert_equal %w[hdr hdr tail], lines
  end

  def test_copy_each_match_to_end
    buf('a1', 'b', 'a2')
    ex(':g/^a/t$')
    assert_equal %w[a1 b a2 a1 a2], lines
  end

  def test_reverse_file_with_move_zero
    buf('1', '2', '3', '4')
    ex(':g/^/m0')
    assert_equal %w[4 3 2 1], lines
  end

  def test_range_limits_marking
    buf('x', 'x', 'x', 'x')
    ex(':2,3g/x/d')
    assert_equal %w[x x], lines
  end

  def test_normal_command
    buf('a', 'b', 'a')
    ex(':g/a/normal A!')
    assert_equal ['a!', 'b', 'a!'], lines
  end

  def test_default_command_lists_matches
    buf('foo', 'bar', 'foo2')
    ex(':g/foo')
    rows = @editor.instance_variable_get(:@list_view).lines.join("\n")
    assert_include rows, 'foo2'
    assert_not_include rows, 'bar'
    assert_equal %w[foo bar foo2], lines
  end

  def test_no_match_reports
    buf('a')
    ex(':g/zzz/d')
    assert_equal %w[a], lines
    assert_match(/E486/, @editor.status_message.to_s)
  end

  def test_sets_last_search_pattern
    buf('a', 'b')
    ex(':g/b/d')
    assert_equal 'b', @editor.instance_variable_get(:@search_pattern)
  end

  def test_empty_pattern_reuses_last_search
    buf('a', 'b', 'a')
    @editor.instance_variable_set(:@search_pattern, 'a')
    ex(':g//d')
    assert_equal %w[b], lines
  end

  def test_nested_global_is_rejected
    buf('a', 'b')
    ex(':g/a/g/b/d')
    assert_equal %w[a b], lines
    assert_match(/E147/, @editor.status_message.to_s)
  end
end

# :normal used to hand Reline keys with no method symbol, so ordinary
# keys were dropped (or raised TypeError) and an unfinished insert left
# the editor stuck in insert mode.
class TestNormalCommand < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.config.editing_mode = :vi_command
    @editor.instance_variable_set(:@buffer_of_lines, [+'one', +'two', +'three'])
  end

  def ex(str)
    Rvim::Command.execute(@editor, Rvim::Command.parse(str))
  end

  def test_dd
    ex(':normal dd')
    assert_equal %w[two three], @editor.buffer_of_lines
  end

  def test_motion_then_edit
    ex(':normal jx')
    assert_equal %w[one wo three], @editor.buffer_of_lines
  end

  def test_insert_is_finished_with_escape
    ex(':normal Ax')
    assert_equal 'onex', @editor.buffer_of_lines[0]
    assert_equal :vi_command, @editor.editing_mode_label
  end
end
