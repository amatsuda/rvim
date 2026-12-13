# frozen_string_literal: true

require_relative 'test_helper'

# :s replacement specials, delimiters, flags, counts and repeats.
class TestSubstituteEx < Test::Unit::TestCase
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

  def test_ampersand_is_whole_match
    buf('foo')
    ex(':s/o+/[&]/')
    assert_equal ['f[oo]'], lines
  end

  def test_escaped_ampersand_is_literal
    buf('foo')
    ex(':s/foo/a\&b/')
    assert_equal ['a&b'], lines
  end

  def test_capture_groups
    buf('john smith')
    ex(':s/(\w+) (\w+)/\2, \1/')
    assert_equal ['smith, john'], lines
  end

  def test_backslash_zero
    buf('ab')
    ex(':s/b/<\0>/')
    assert_equal ['a<b>'], lines
  end

  def test_backslash_r_splits_line
    buf('a,b,c', 'z')
    ex(':s/,/\r/g')
    assert_equal %w[a b c z], lines
  end

  def test_split_lines_keep_range_aligned
    buf('a,b', 'c,d')
    ex(':%s/,/\r/')
    assert_equal %w[a b c d], lines
  end

  def test_case_modifiers
    buf('hello world')
    ex(':s/(\w+) (\w+)/\u\1 \U\2\E!/')
    assert_equal ['Hello WORLD!'], lines
  end

  def test_lowercase_modifier
    buf('ABC')
    ex(':s/ABC/\L&/')
    assert_equal ['abc'], lines
  end

  def test_tab
    buf('a b')
    ex(':s/ /\t/')
    assert_equal ["a\tb"], lines
  end

  def test_other_delimiters
    buf('/usr/bin')
    ex(':s#/usr#/opt#')
    assert_equal ['/opt/bin'], lines
    ex(':s|bin|sbin|')
    # `|` is not a valid delimiter (it separates commands) — unchanged.
    assert_equal ['/opt/bin'], lines
    ex(':s,bin,sbin,')
    assert_equal ['/opt/sbin'], lines
  end

  def test_escaped_delimiter_in_pattern_and_replacement
    buf("a/b")
    ex(%q{:s/\//-/})
    assert_equal ["a-b"], lines
    ex(%q{:s/-/\//})
    assert_equal ["a/b"], lines
  end

  def test_long_name
    buf('aaa')
    ex(':substitute/a/b/g')
    assert_equal ['bbb'], lines
  end

  def test_empty_pattern_uses_last_search
    buf('foo bar')
    @editor.instance_variable_set(:@search_pattern, 'bar')
    ex(':s//baz/')
    assert_equal ['foo baz'], lines
  end

  def test_sets_last_search_pattern
    buf('x')
    ex(':s/x/y/')
    assert_equal 'x', @editor.instance_variable_get(:@search_pattern)
  end

  def test_tilde_is_previous_replacement
    buf('a b')
    ex(':s/a/X/')
    ex(':s/b/~~/')
    assert_equal ['X XX'], lines
  end

  def test_repeat_with_bare_s_and_ampersand
    buf('a a', 'a a')
    ex(':s/a/b/')
    @editor.instance_variable_set(:@line_index, 1)
    ex(':s')
    assert_equal ['b a', 'b a'], lines
    ex(':&&')
    assert_equal ['b a', 'b b'], lines
  end

  def test_repeat_with_new_flags
    buf('a a a')
    ex(':s/a/b/')
    ex(':s g')
    assert_equal ['b b b'], lines
  end

  def test_n_flag_counts_without_changing
    buf('a a', 'b', 'a')
    ex(':%s/a//gn')
    assert_equal ['a a', 'b', 'a'], lines
    assert_equal '3 matches on 2 lines', @editor.status_message
  end

  def test_not_found_and_e_flag
    buf('a')
    ex(':s/zzz/y/')
    assert_match(/E486/, @editor.status_message.to_s)
    @editor.status_message = nil
    ex(':s/zzz/y/e')
    assert_nil @editor.status_message
  end

  def test_capital_I_forces_case_sensitive
    @editor.settings.set(:ignorecase, true)
    buf('Foo foo')
    ex(':s/foo/x/I')
    assert_equal ['Foo x'], lines
  end

  def test_count_after_flags
    buf('a', 'a', 'a', 'a')
    ex(':s/a/b/ 2')
    assert_equal %w[b b a a], lines
  end

  def test_gdefault_inverts_g
    @editor.settings.set(:gdefault, true)
    buf('a a')
    ex(':s/a/b/')
    assert_equal ['b b'], lines
    buf('a a')
    ex(':s/a/b/g')
    assert_equal ['b a'], lines
  end

  def test_cursor_lands_on_last_substituted_line
    buf('a', 'b', 'a', 'c')
    ex(':%s/a/x/')
    assert_equal 2, @editor.line_index
  end

  def test_sp_and_sil_are_not_substitutes
    assert_not_equal :sub, Rvim::Command.parse(':sp').verb
    assert_not_equal :sub, Rvim::Command.parse(':sil echo 1').verb
    assert_not_equal :sub, Rvim::Command.parse(':set ts=4').verb
    assert_not_equal :sub, Rvim::Command.parse(':sort').verb
  end

  # -- confirm ----------------------------------------------------------

  def answer(ch)
    @editor.send(:handle_confirm_key, Reline::Key.new(ch, nil, false))
  end

  def test_confirm_yes_no
    buf('a a a')
    ex(':s/a/b/gc')
    answer('y')
    answer('n')
    answer('y')
    assert_equal ['b a b'], lines
  end

  def test_confirm_all
    buf('a a', 'a')
    ex(':%s/a/b/gc')
    answer('n')
    answer('a')
    assert_equal ['a b', 'b'], lines
  end

  def test_confirm_quit_and_last
    buf('a a a')
    ex(':s/a/b/gc')
    answer('l')
    assert_equal ['b a a'], lines
    buf('a a a')
    ex(':s/a/b/gc')
    answer('y')
    answer('q')
    assert_equal ['b a a'], lines
  end

  def test_confirm_without_g_asks_once_per_line
    buf('a a', 'a a')
    ex(':%s/a/b/c')
    answer('y')
    answer('y')
    assert_equal ['b a', 'b a'], lines
  end
end
