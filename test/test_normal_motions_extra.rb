# frozen_string_literal: true

require_relative 'test_helper'

class TestNormalMotionsExtra < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.open(nil)
    @editor.config.editing_mode = :vi_command
  end

  def run_keys(keys, lines, line: 0, col: 0)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, line)
    @editor.instance_variable_set(:@byte_pointer, col)
    keys.each_char { |ch| @editor.feed_key(ch) }
    @editor.buffer_of_lines
  end

  def cursor = [@editor.line_index, @editor.byte_pointer]

  # ; and ,
  def test_semicolon_repeats_f
    run_keys('fa;', ['xaxa'])
    assert_equal [0, 3], cursor
  end

  def test_comma_reverses
    run_keys('fa;,', ['xaxa'])
    assert_equal [0, 1], cursor
  end

  def test_semicolon_after_t_does_not_stick
    run_keys('t,;', ['a,b,c'])
    assert_equal [0, 2], cursor
  end

  def test_semicolon_after_F
    run_keys('Fa;', ['axaxx'], col: 4)
    assert_equal [0, 0], cursor
  end

  def test_d_semicolon_is_inclusive_forward
    assert_equal ['ac'], run_keys('f,d;', ['a,b,c'])
  end

  # line motions
  def test_plus_minus_enter_underscore
    run_keys('+', ['a', '  b'])
    assert_equal [1, 2], cursor
    run_keys('-', ['  a', 'b'], line: 1)
    assert_equal [0, 2], cursor
    run_keys("\r", ['a', '  b'])
    assert_equal [1, 2], cursor
    run_keys('_', ['  abc'], col: 4)
    assert_equal [0, 2], cursor
  end

  def test_d_plus_is_linewise
    assert_equal %w[c], run_keys('d+', %w[a b c])
  end

  def test_g_underscore
    run_keys('g_', ['abc  '])
    assert_equal [0, 2], cursor
  end

  def test_ge
    run_keys('ge', ['foo bar'], col: 4)
    assert_equal [0, 2], cursor
    run_keys('ge', ['foo', 'bar'], line: 1)
    assert_equal [0, 2], cursor
  end

  def test_dge_is_inclusive
    assert_equal ['foar'], run_keys('dge', ['foo bar'], col: 4)
  end

  def test_percent_with_count
    run_keys('50%', %w[a b c d])
    assert_equal 1, @editor.line_index
  end

  # Y, I, gI
  def test_Y_yanks_to_end_of_line
    run_keys('Y', ['abc'], col: 1)
    assert_equal 'bc', @editor.read_register('"').text
  end

  def test_I_inserts_at_first_nonblank
    assert_equal ['  -a'], run_keys("I-\e", ['  a'], col: 2)
  end

  def test_gI_inserts_at_column_zero
    assert_equal ['-  a'], run_keys("gI-\e", ['  a'], col: 2)
  end

  # joins
  def test_J_with_count_joins_count_lines
    assert_equal ['a b c', 'd'], run_keys('3J', %w[a b c d])
  end

  def test_J_spacing_rules
    assert_equal ['a b'], run_keys('J', ['a', '   b'])
    assert_equal ['a'], run_keys('J', ['a', ''])
    assert_equal ['f(x)'], run_keys('J', ['f(x', ')'])
    assert_equal ['a  b'], run_keys('J', ['a  ', 'b'])
  end

  def test_gJ_keeps_whitespace
    assert_equal ['a  b'], run_keys('gJ', ['a', '  b'])
  end

  def test_visual_J
    assert_equal ['a b', 'c'], run_keys('vjJ', %w[a b c])
    assert_equal ['a b'], run_keys('vJ', %w[a b])
  end

  # case
  def test_tilde_is_unicode_aware
    assert_equal ['Éa'], run_keys('~', ['éa'])
    assert_equal ['ABc'], run_keys('2~', ['abc'])
  end

  def test_rot13_and_long_case_forms
    assert_equal ['nop'], run_keys('g?g?', ['abc'])
    assert_equal ['nop'], run_keys('g??', ['abc'])
    assert_equal ['ABC'], run_keys('gUgU', ['abc'])
    assert_equal ['abc'], run_keys('gugu', ['ABC'])
  end

  # tag text objects
  def test_tag_objects
    assert_equal ['<a></a>'], run_keys('dit', ['<a>hi</a>'], col: 4)
    assert_equal ['xy'], run_keys('dat', ['x<a>hi</a>y'], col: 5)
    assert_equal ['<div><p></p></div>'], run_keys('dit', ['<div><p>in</p></div>'], col: 8)
    assert_equal ['<ul>', '<li></li>', '</ul>'], run_keys('dit', ['<ul>', '<li>x</li>', '</ul>'], line: 1, col: 4)
  end
end
