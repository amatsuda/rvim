# frozen_string_literal: true

require_relative 'test_helper'

# Expected values were taken from NeoVim.
class TestVisualPaste < Test::Unit::TestCase
  CTRL_V = "\x16"

  def setup
    @clipboard = FakeClipboard.new
    Rvim::SystemClipboard.stand_in = @clipboard
    @editor = Rvim::Editor.new(Reline.core.config)
    @editor.settings.set(:clipboard, '')
  end

  def teardown
    Rvim::SystemClipboard.stand_in = nil
  end

  def type(keys)
    keys.each_char do |ch|
      sym = @editor.send(:synthesize_key, ch).method_symbol
      @editor.update(Reline::Key.new(ch, sym, false))
    end
  end

  def setup_buffer(*lines)
    @editor.instance_variable_set(:@buffer_of_lines, lines.map { |l| +l })
    @editor.instance_variable_set(:@line_index, 0)
    @editor.instance_variable_set(:@byte_pointer, 0)
    @editor.instance_variable_set(:@undo_redo_history, [[lines.map { |l| +l }, 0, 0]])
    @editor.instance_variable_set(:@undo_redo_index, 0)
    @editor.config.editing_mode = :vi_command
  end

  def assert_paste(expected, lines, text, kind, keys)
    setup_buffer(*lines)
    @editor.write_register(text, kind)
    type(keys)
    assert_equal expected, @editor.buffer_of_lines
    assert_nil @editor.visual_mode
  end

  def unnamed
    entry = @editor.read_register
    [entry.text, entry.kind]
  end

  def cursor
    [@editor.line_index, @editor.byte_pointer]
  end

  def test_p_swaps_the_selection_with_the_register
    assert_paste ['A'], ['B'], 'A', :char, 'vp'
    assert_equal ['B', :char], unnamed
  end

  def test_P_keeps_the_register
    assert_paste ['xAy'], ['xBy'], 'A', :char, 'lvP'
    assert_equal ['A', :char], unnamed
  end

  def test_p_swaps_through_the_system_clipboard
    @editor.settings.set(:clipboard, 'unnamedplus')
    setup_buffer('B')
    @clipboard.text = 'A'
    type('vp')
    assert_equal ['A'], @editor.buffer_of_lines
    assert_equal ['B'], @clipboard.writes
  end

  def test_charwise_selection
    assert_paste %w[xyA next], %w[xyB next], 'A', :char, '$vp'
    assert_paste %w[aXYf ghi], %w[abc def ghi], 'XY', :char, 'lvjp'
    assert_equal [0, 2], cursor
    assert_paste %w[aX Yc], ['abc'], "X\nY", :char, 'lvp'
    assert_equal [0, 1], cursor
    assert_paste %w[a L c z], %w[abc z], 'L', :line, 'lvp'
    assert_equal [1, 0], cursor
    assert_paste %w[aXc dYef], %w[abc def], %w[X Y], :block, 'lvp'
    assert_paste ['あ漢字う'], ['あいう'], '漢字', :char, 'lvp'
    assert_equal [0, 6], cursor
  end

  def test_linewise_selection
    assert_paste %w[a X c], %w[a b c], 'X', :char, 'jVp'
    assert_equal ['b', :line], unnamed
    assert_equal [1, 0], cursor
    assert_paste %w[a L M c], %w[a b c], "L\nM", :line, 'jVp'
    assert_paste %w[a L], %w[a b], 'L', :line, 'jVp'
    assert_equal [1, 0], cursor
    assert_paste ['L'], ['a'], 'L', :line, 'Vp'
    assert_paste %w[abc X Y ghi], %w[abc def ghi], %w[X Y], :block, 'jVp'
  end

  def test_blockwise_selection
    assert_paste %w[aXYc dXYf], %w[abc def], 'XY', :char, "l#{CTRL_V}jp"
    assert_equal [0, 2], cursor
    assert_paste %w[aXc dYf], %w[abc def], %w[X Y], :block, "l#{CTRL_V}jp"
    assert_paste %w[ac df L z], %w[abc def z], 'L', :line, "l#{CTRL_V}jp"
    assert_equal [2, 0], cursor
    assert_paste %w[abXd d abXd], %w[abcd d abcd], 'X', :char, "ll#{CTRL_V}jjp"
  end

  def test_count
    assert_paste ['xAAAy'], ['xBy'], 'A', :char, 'lv3p'
    assert_paste %w[a L L c], %w[a b c], 'L', :line, 'jV2p'
    type('l')
    assert_equal 1, @editor.line_index, 'the count is used up'
  end

  def test_named_register
    setup_buffer('xBy')
    @editor.write_register('A', :char, register: 'a')
    @editor.write_register('other', :char, register: 'b')
    type('lv"ap')
    assert_equal ['xAy'], @editor.buffer_of_lines
    assert_equal ['B', :char], unnamed
  end

  def test_paste_is_one_undo_step
    assert_paste ['xBy'], ['xBy'], 'A', :char, 'lvpu'
  end

  def test_visual_delete_can_be_undone
    setup_buffer('xBy')
    type('lvd')
    assert_equal ['xy'], @editor.buffer_of_lines
    type('u')
    assert_equal ['xBy'], @editor.buffer_of_lines
  end

  def test_visual_change_stays_one_undo_step
    setup_buffer('xBy')
    type("lvcnew\e")
    assert_equal ['xnewy'], @editor.buffer_of_lines
    type('u')
    assert_equal ['xBy'], @editor.buffer_of_lines
  end

  def test_find_target_is_not_taken_as_a_visual_command
    setup_buffer('abcdef')
    type('vfdy')
    assert_equal ['abcdef'], @editor.buffer_of_lines
    assert_equal ['abcd', :char], unnamed
  end

  # ----- black hole register -----

  def test_black_hole_delete_leaves_registers_alone
    setup_buffer('abc', 'def')
    @editor.write_register('A', :char)
    type('"_x')
    type('"_dd')
    assert_equal ['def'], @editor.buffer_of_lines
    assert_equal ['A', :char], unnamed
    assert_nil @editor.read_register('1')
  end

  def test_register_prefix_applies_to_one_command
    ['"_x', '"_D', '"_dj', '"_l'].each do |keys|
      setup_buffer('abc')
      @editor.write_register('A', :char)
      type("#{keys}ix\e")
      type('yy')
      assert_equal :line, unnamed.last, "yank after #{keys}"
    end
    setup_buffer('a', 'b', 'c')
    type('"q2dd')
    assert_equal "a\nb", @editor.read_register('q').text, 'survives a count'
  end

  def test_black_hole_substitute_leaves_registers_alone
    setup_buffer('abc')
    @editor.write_register('A', :char)
    type("\"_sX\e")
    assert_equal ['Xbc'], @editor.buffer_of_lines
    assert_equal ['A', :char], unnamed
  end

  def test_black_hole_paste_mapping_keeps_the_yank
    @editor.keymap.add(:visual, 'p', '"_xP', recursive: false)
    assert_paste ['A'], ['B'], 'A', :char, 'vp'
    assert_equal ['A', :char], unnamed
  end
end
