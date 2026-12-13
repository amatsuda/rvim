# frozen_string_literal: true

require_relative 'test_helper'
require 'tempfile'

# A modeline comes from the file being opened, i.e. from whoever wrote
# that file. Options that name programs to run, files to write, or
# expressions to evaluate must not be settable that way (vim marks them
# P_SECURE / P_MLE), otherwise opening a crafted file and pressing `K`,
# `=`, `:make` or `:!` executes attacker-chosen commands.
class TestModelineSecurity < Test::Unit::TestCase
  def setup
    @editor = Rvim::Editor.new(Reline.core.config)
  end

  def open_with(text)
    f = Tempfile.new(['ml', '.txt'])
    f.write(text)
    f.close
    @editor.open(f.path)
  ensure
    f&.unlink
  end

  def test_program_options_are_ignored
    defaults = %i[shell keywordprg equalprg formatprg makeprg grepprg shellcmdflag].to_h { |o| [o, @editor.settings.get(o)] }
    open_with("# vim: set shell=/tmp/x keywordprg=/tmp/x equalprg=/tmp/x formatprg=/tmp/x makeprg=/tmp/x grepprg=/tmp/x shcf=-x ts=4 :\n")
    defaults.each { |opt, val| assert_equal val, @editor.settings.get(opt), "modeline must not set #{opt}" }
    assert_equal 4, @editor.settings.get(:tabstop), 'harmless options still apply'
  end

  def test_short_names_are_ignored_too
    sh = @editor.settings.get(:shell)
    kp = @editor.settings.get(:keywordprg)
    open_with("# vim: set sh=/tmp/x kp=/tmp/x :\n")
    assert_equal sh, @editor.settings.get(:shell)
    assert_equal kp, @editor.settings.get(:keywordprg)
  end

  def test_expression_and_path_options_are_ignored
    before = %i[foldexpr indentexpr runtimepath backupdir directory exrc secure lsp_enabled].to_h { |o| [o, @editor.settings.get(o)] }
    open_with("# vim: set foldexpr=x indentexpr=x rtp=/tmp bdir=/tmp dir=/tmp exrc nosecure lsp_enabled :\n")
    before.each { |opt, val| assert_equal val, @editor.settings.get(opt), "modeline must not set #{opt}" }
  end

  def test_vim_colon_needs_leading_blank
    # vim only recognizes "vim:" at line start or after whitespace; a
    # filename like "foo.vim:" in prose is not a modeline.
    assert_nil Rvim::Modeline.parse('see config.vim: ts=4')
    assert_equal %w[ts=4], Rvim::Modeline.parse('vim: ts=4')
  end
end
