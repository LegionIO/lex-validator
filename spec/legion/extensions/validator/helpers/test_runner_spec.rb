# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Helpers::TestRunner do
  include_context 'a configured project'

  describe '.project_path' do
    it 'uses operator settings and matches the owner as well as the name' do
      expect(described_class.project_path(repo: { owner: 'example', name: 'ruby' })).to eq(project)
      expect(described_class.project_path(repo: { owner: 'other', name: 'ruby' })).to be_nil
      expect(described_class.project_path(repo: { name: 'example/ruby' })).to be_nil
    end

    it 'does not accept an arbitrary path' do
      expect(described_class.verify_project(worktree_path: File.join(project, 'tmp'))).to include(success: false, error: :unapproved_project)
      expect(bundler).not_to have_received(:verify_project)
    end

    it 'does not call older versions of Exec without project verification' do
      stub_const('Legion::Extensions::Exec::Runners::Bundler', Module.new)
      expect(described_class.verify_project(worktree_path: project)).to eq(success: false, error: :exec_unavailable)
    end
  end

  describe '.run_tests' do
    it 'uses real example counts and excludes pending from passed' do
      suite[:pending] = 2
      expect(described_class.run_tests(worktree_path: project)).to include(success: true, total: 8, passed: 6, failures: 0, pass_rate: 0.75)
    end

    it 'retains failure counts for feedback' do
      suite.merge!(failures: 3, passed: false)
      expect(described_class.run_tests(worktree_path: project)).to include(success: false, failures: 3, passed: 5, pass_rate: 0.625)
    end

    it 'returns no pass rate for an unassessed suite' do
      expect(described_class.run_tests(worktree_path: nil)).to include(success: false, status: :unassessed, pass_rate: nil, total: nil)
    end
  end

  describe '.run_lint' do
    it 'preserves offenses from RuboCop' do
      lint[:offenses] = 3
      expect(described_class.run_lint(worktree_path: project)).to include(success: false, clean: false, offenses: 3)
    end

    it 'does not treat missing RuboCop evidence as clean' do
      verification.delete(:rubocop)
      expect(described_class.run_lint(worktree_path: project)).to include(success: false, clean: false, offenses: nil)
    end
  end

  describe '.run_security_scan' do
    let(:file) { 'lib/legion/extensions/validator/version.rb' }
    let(:evaluator) { double('security evaluator') }

    before do
      plugin = stub_const('Legion::Extensions::Eval::Evaluators::SecurityEvaluator', Class.new)
      allow(plugin).to receive(:new).and_return(evaluator)
      allow(evaluator).to receive(:check).with(code: File.binread(file)).and_return(passed: true, flagged: [])
    end

    it 'checks the actual file once even when duplicated' do
      result = described_class.run_security_scan(worktree_path: project, file_paths: [file, file])
      expect(result).to include(success: true, clean: true, files_scanned: 1)
      expect(evaluator).to have_received(:check).once
    end

    it 'returns findings without exposing source' do
      allow(evaluator).to receive(:check).and_return(passed: false, flagged: [{ line: 1, pattern: :example, match: 'source' }])
      result = described_class.run_security_scan(worktree_path: project, file_paths: [file])
      expect(result).to include(success: false, status: :failed, clean: false, findings: [{ path: file, line: 1, pattern: :example }])
    end

    it 'rejects an invalid evaluator response' do
      allow(evaluator).to receive(:check).and_return(passed: true)
      result = described_class.run_security_scan(worktree_path: project, file_paths: [file])
      expect(result).to include(success: false, status: :unassessed, clean: false)
    end

    it 'rejects missing, unsupported, absolute or escaping paths before reading' do
      [[], ['README.md'], ['missing.rb'], ["../#{file}"], [File.join(project, file)], [nil], ["\0.rb"]].each do |files|
        result = described_class.run_security_scan(worktree_path: project, file_paths: files)
        expect(result).to include(success: false, status: :unassessed, clean: false, files_scanned: 0)
      end
      expect(evaluator).not_to have_received(:check)
    end

    it 'rejects a symlink before passing source to the evaluator' do
      allow(File).to receive(:realpath).and_call_original
      allow(File).to receive(:realpath).with(File.join(project, file)).and_return(File.join(project, 'other.rb'))
      result = described_class.run_security_scan(worktree_path: project, file_paths: [file])
      expect(result).to include(success: false, error: :invalid_files)
      expect(evaluator).not_to have_received(:check)
    end
  end
end
