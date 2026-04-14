# frozen_string_literal: true

RSpec.describe Legion::Extensions::Validator::Helpers::TestRunner do
  describe '.run_tests' do
    it 'returns a result hash with success key' do
      result = described_class.run_tests(worktree_path: '/tmp/test-worktree')
      expect(result).to have_key(:success)
    end

    it 'returns pass_rate between 0.0 and 1.0' do
      result = described_class.run_tests(worktree_path: '/tmp/test-worktree')
      expect(result[:pass_rate]).to be_between(0.0, 1.0)
    end

    it 'returns total example count' do
      result = described_class.run_tests(worktree_path: '/tmp/test-worktree')
      expect(result[:total]).to be_a(Integer)
    end

    it 'returns failure count' do
      result = described_class.run_tests(worktree_path: '/tmp/test-worktree')
      expect(result[:failures]).to be_a(Integer)
    end
  end

  describe '.run_lint' do
    it 'returns a result hash with success key' do
      result = described_class.run_lint(worktree_path: '/tmp/test-worktree')
      expect(result).to have_key(:success)
    end

    it 'returns offense count' do
      result = described_class.run_lint(worktree_path: '/tmp/test-worktree')
      expect(result[:offenses]).to be_a(Integer)
    end

    it 'returns clean boolean' do
      result = described_class.run_lint(worktree_path: '/tmp/test-worktree')
      expect(result[:clean]).to be(true).or be(false)
    end
  end

  describe '.run_security_scan' do
    it 'returns a result hash with success key' do
      result = described_class.run_security_scan(file_paths: ['lib/foo.rb'], worktree_path: '/tmp/test')
      expect(result).to have_key(:success)
    end

    it 'returns findings array' do
      result = described_class.run_security_scan(file_paths: ['lib/foo.rb'], worktree_path: '/tmp/test')
      expect(result[:findings]).to be_an(Array)
    end

    it 'returns clean boolean' do
      result = described_class.run_security_scan(file_paths: [], worktree_path: '/tmp/test')
      expect(result[:clean]).to be true
    end
  end
end
