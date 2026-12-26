{
  Anvil Version Control Engine
  Copyright (c) 2026 Aneesh Krishna
  All rights reserved.

  Integration test suite verifying end-to-end repository lifecycle
  and CLI command workflows.
  Free Pascal Mode: ObjFPC with LongStrings enabled.
}

unit test_cli_workflow;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, BaseUnix,
  anvil_types, anvil_errors, anvil_cli_router, anvil_utils,
  anvil_hash, anvil_index, anvil_index_entry, anvil_object, anvil_odb, anvil_ref;

procedure RunCliWorkflowTests(var PassedTests, TotalTests: Integer);

implementation

procedure AssertTrue(Cond: Boolean; const Msg: string; var PassCount, TotalCount: Integer);
begin
  Inc(TotalCount);
  if Cond then
  begin
    Inc(PassCount);
    Writeln('  [PASS] ', Msg);
  end
  else
    Writeln('  [FAIL] ', Msg);
end;

procedure AssertEquals(Expected, Actual: Integer; const Msg: string; var PassCount, TotalCount: Integer);
begin
  Inc(TotalCount);
  if Expected = Actual then
  begin
    Inc(PassCount);
    Writeln('  [PASS] ', Msg);
  end
  else
    Writeln(Format('  [FAIL] %s (Expected %d, got %d)', [Msg, Expected, Actual]));
end;

function RunCli(const Cmd: string; const Args: array of string): Integer;
var
  ArgsArr: TStringArray;
  I: Integer;
begin
  SetLength(ArgsArr, Length(Args));
  for I := 0 to Length(Args) - 1 do
    ArgsArr[I] := Args[I];
  Result := DispatchCliCommand(Cmd, ArgsArr);
end;

function CaptureCliOutput(const Cmd: string; const Args: array of string;
  const CapturePath: string; out Code: Integer): string;
begin
  Flush(Output);
  Assign(Output, CapturePath);
  Rewrite(Output);
  try
    Code := RunCli(Cmd, Args);
  finally
    Close(Output);
    Assign(Output, '');
    Rewrite(Output);
  end;
  Result := ReadEntireFileString(CapturePath);
end;

procedure AssertCliOutput(const Cmd: string; const Args: array of string; const CapturePath,
  Expected, Msg: string; var PassedTests, TotalTests: Integer; ExpectedCode: Integer = 0);
var
  Code: Integer;
  Actual: string;
begin
  Actual := CaptureCliOutput(Cmd, Args, CapturePath, Code);
  AssertTrue((Code = ExpectedCode) and (Actual = Expected), Msg, PassedTests, TotalTests);
end;

procedure RunCliWorkflowTests(var PassedTests, TotalTests: Integer);
const
  BinaryBlob = 'a'#0'b'#$FF#13#10;
  IgnoredUpdate = 'after'#10;
var
  OriginalDir, TestDir, BoundaryDir, SavedIndex, SavedMath, StagedIndex, CommitBefore, ConflictDir, ConflictText, ModeDir, StatusText, PickDir, TopicId: string;
  BinaryBlobId, EmptyBlobId, ListingTreeId, IncompleteTreeId, TreeListing, CapturePath, DiffPath, DiffIndex, LogOutput: string;
  BinaryBlobObjectId, EmptyTreeId, MissingTreeId, HeadId: TObjectId;
  Code: Integer;
  Index: TIndex;
  Odb: TObjectDatabase;
  RefMgr: TRefManager;
  Tree: TTreeObject;
  Entry: TIndexEntry;
begin
  Writeln('=== Running End-to-End CLI Integration Workflow ===');

  OriginalDir := GetCurrentDir;
  TestDir := '/tmp/anvil_cli_test_' + IntToStr(Random(1000000));
  EnsureDirectoryExists(TestDir);

  try
    SetCurrentDir(TestDir);

    { 1. anvil init }
    Code := RunCli('init', []);
    AssertEquals(0, Code, 'anvil init creates repository', PassedTests, TotalTests);
    AssertTrue(DirectoryExists(JoinPaths(TestDir, '.anvil')), '.anvil directory exists', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/HEAD')), '.anvil/HEAD exists', PassedTests, TotalTests);

    { 2. Create initial source files }
    WriteEntireFileString(JoinPaths(TestDir, 'app.pas'),
      'program App;'#10 +
      'begin'#10 +
      '  Writeln(''Hello Anvil'');'#10 +
      'end.'#10);

    WriteEntireFileString(JoinPaths(TestDir, 'math.pas'),
      'unit Math;'#10 +
      'interface'#10 +
      'function Add(A, B: Integer): Integer;'#10 +
      'implementation'#10 +
      'function Add(A, B: Integer): Integer; begin Result := A + B; end;'#10 +
      'end.'#10);

    { 3. anvil status }
    AssertEquals(0, RunCli('hash-object', ['-t', 'blob', 'app.pas']), 'hash-object accepts an explicit blob type', PassedTests, TotalTests);
    AssertEquals(1, RunCli('hash-object', ['-w', '-t', 'tree', 'app.pas']), 'hash-object rejects unsupported types instead of writing a blob', PassedTests, TotalTests);
    CapturePath := JoinPaths(TestDir, '.anvil/hash-output');
    WriteEntireFileString(JoinPaths(TestDir, 'hash-block-fixture'), StringOfChar('x', 8192) + 'y'#0);
    try
      AssertCliOutput('hash-object', ['hash-block-fixture'], CapturePath,
        '4968530b8ee7d41b03d215b2230b4cb2220767c0'#10,
        'Read-only hashing preserves a binary tail across input blocks', PassedTests, TotalTests);
    finally
      DeleteFile(JoinPaths(TestDir, 'hash-block-fixture'));
    end;
    WriteEntireFileString(JoinPaths(TestDir, '-w'), 'option-shaped contents'#10);
    try
      AssertCliOutput('hash-object', ['--', '-w'], CapturePath,
        '0be834ee1662fac144be689b91b8e92767f5edc4'#10,
        'hash-object accepts an option-shaped filename after --', PassedTests, TotalTests);
      Odb := TObjectDatabase.Create(JoinPaths(TestDir, '.anvil/objects'));
      try
        AssertTrue(not Odb.Exists(HexToObjectId('0be834ee1662fac144be689b91b8e92767f5edc4')),
          'A filename of -w does not enable writing', PassedTests, TotalTests);
        AssertCliOutput('hash-object', ['-w', '--', '-w'], CapturePath,
          '0be834ee1662fac144be689b91b8e92767f5edc4'#10,
          'The explicit write option still works before --', PassedTests, TotalTests);
        AssertTrue(Odb.Exists(HexToObjectId('0be834ee1662fac144be689b91b8e92767f5edc4')),
          'The explicit -w stores the hashed object', PassedTests, TotalTests);
      finally
        Odb.Free;
      end;
      AssertEquals(1, RunCli('hash-object', ['app.pas', '-t']),
        'hash-object requires a value for -t', PassedTests, TotalTests);
    finally
      DeleteFile(JoinPaths(TestDir, '-w'));
      DeleteFile(CapturePath);
    end;
    Code := RunCli('status', []);
    AssertEquals(0, Code, 'anvil status on untracked files', PassedTests, TotalTests);

    { 4. anvil add . }
    Code := RunCli('add', ['.']);
    AssertEquals(0, Code, 'anvil add . stages files', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/index')), 'Index file written after add', PassedTests, TotalTests);

    { 5. anvil commit }
    Code := RunCli('commit', ['-m', 'feat: initial project structure']);
    AssertEquals(0, Code, 'anvil commit succeeds', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/refs/heads/main')), 'Branch refs/heads/main exists', PassedTests, TotalTests);

    SavedMath := ReadEntireFileString(JoinPaths(TestDir, 'math.pas'));
    SavedIndex := ReadEntireFileString(JoinPaths(TestDir, '.anvil/index'));
    try
      AssertEquals(1, RunCli('rm', ['math.pas', 'missing-path-fixture.txt']),
        'Removing several paths reports an unmatched operand', PassedTests, TotalTests);
      AssertTrue(FileExists(JoinPaths(TestDir, 'math.pas')),
        'Unmatched removal operand leaves the earlier working file intact', PassedTests, TotalTests);
      AssertTrue(SavedIndex = ReadEntireFileString(JoinPaths(TestDir, '.anvil/index')),
        'Unmatched removal operand leaves the index intact', PassedTests, TotalTests);
    finally
      if not FileExists(JoinPaths(TestDir, 'math.pas')) then
        WriteEntireFileString(JoinPaths(TestDir, 'math.pas'), SavedMath);
    end;
    try
      WriteEntireFileString(JoinPaths(TestDir, 'math.pas'), 'working edit'#10);
      AssertEquals(1, RunCli('rm', ['math.pas']),
        'Regular removal refuses an unstaged edit', PassedTests, TotalTests);
      AssertTrue(FileExists(JoinPaths(TestDir, 'math.pas')),
        'Refusing an unstaged edit keeps the file', PassedTests, TotalTests);

      WriteEntireFileString(JoinPaths(TestDir, 'math.pas'), 'staged edit'#10);
      AssertEquals(0, RunCli('add', ['math.pas']), 'Stage a changed removal fixture', PassedTests, TotalTests);
      AssertEquals(1, RunCli('rm', ['math.pas']),
        'Regular removal refuses a staged edit', PassedTests, TotalTests);
      AssertTrue(FileExists(JoinPaths(TestDir, 'math.pas')),
        'Refusing a staged edit keeps the file', PassedTests, TotalTests);
      AssertEquals(0, RunCli('rm', ['-f', 'math.pas']),
        'Explicit force removes a changed fixture', PassedTests, TotalTests);
      AssertTrue(not FileExists(JoinPaths(TestDir, 'math.pas')),
        'Forced regular removal deletes the file', PassedTests, TotalTests);
    finally
      WriteEntireFileString(JoinPaths(TestDir, '.anvil/index'), SavedIndex);
      WriteEntireFileString(JoinPaths(TestDir, 'math.pas'), SavedMath);
    end;
    try
      WriteEntireFileString(JoinPaths(TestDir, 'math.pas'), 'unique staged edit'#10);
      AssertEquals(0, RunCli('add', ['math.pas']), 'Stage a distinct cached removal fixture', PassedTests, TotalTests);
      StagedIndex := ReadEntireFileString(JoinPaths(TestDir, '.anvil/index'));
      WriteEntireFileString(JoinPaths(TestDir, 'math.pas'), 'different working edit'#10);
      AssertEquals(1, RunCli('rm', ['--cached', 'math.pas']),
        'Cached removal refuses to drop a unique staged version', PassedTests, TotalTests);
      AssertTrue(StagedIndex = ReadEntireFileString(JoinPaths(TestDir, '.anvil/index')),
        'Refusing cached removal preserves the staged version', PassedTests, TotalTests);
      AssertEquals(0, RunCli('rm', ['--cached', '-f', 'math.pas']),
        'Force allows an intentional cached removal', PassedTests, TotalTests);
      AssertTrue(ReadEntireFileString(JoinPaths(TestDir, 'math.pas')) = 'different working edit'#10,
        'Forced cached removal preserves the working file', PassedTests, TotalTests);
    finally
      WriteEntireFileString(JoinPaths(TestDir, '.anvil/index'), SavedIndex);
      WriteEntireFileString(JoinPaths(TestDir, 'math.pas'), SavedMath);
    end;

    { 6. anvil branch feature }
    Code := RunCli('branch', ['feature']);
    AssertEquals(0, Code, 'anvil branch feature creates new branch', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/refs/heads/feature')), 'refs/heads/feature created', PassedTests, TotalTests);

    { 7. anvil checkout feature }
    Code := RunCli('checkout', ['feature']);
    AssertEquals(0, Code, 'anvil checkout feature switches branch', PassedTests, TotalTests);

    { 8. Add file in feature branch }
    WriteEntireFileString(JoinPaths(TestDir, 'utils.pas'),
      'unit Utils;'#10 +
      'interface'#10 +
      'procedure Log(const S: string);'#10 +
      'implementation'#10 +
      'procedure Log(const S: string); begin Writeln(S); end;'#10 +
      'end.'#10);

    Code := RunCli('add', ['utils.pas']);
    AssertEquals(0, Code, 'anvil add utils.pas in feature branch', PassedTests, TotalTests);

    Code := RunCli('commit', ['-m', 'feat(utils): add logger utility'#10#10'Keep diagnostics in one place.'#10'Preserve the original line order.']);
    AssertEquals(0, Code, 'anvil commit in feature branch succeeds', PassedTests, TotalTests);
    AssertEquals(0, RunCli('branch', ['deletion-fixture']),
      'Create a second reference to the unmerged work', PassedTests, TotalTests);

    { 9. anvil checkout main }
    Code := RunCli('checkout', ['main']);
    AssertEquals(0, Code, 'anvil checkout main switches back', PassedTests, TotalTests);
    AssertTrue(not FileExists(JoinPaths(TestDir, 'utils.pas')), 'utils.pas not in main working tree', PassedTests, TotalTests);
    AssertEquals(1, RunCli('branch', ['-d', 'deletion-fixture']),
      'Branch deletion refuses an unmerged branch', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/refs/heads/deletion-fixture')),
      'A refused deletion preserves the branch reference', PassedTests, TotalTests);
    AssertEquals(0, RunCli('branch', ['-D', 'deletion-fixture']),
      'Explicit force deletes the unmerged branch reference', PassedTests, TotalTests);

    { 10. anvil merge feature }
    Code := RunCli('merge', ['feature']);
    AssertEquals(0, Code, 'anvil merge feature succeeds via fast-forward', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(TestDir, 'utils.pas')), 'utils.pas present after merge', PassedTests, TotalTests);
    AssertEquals(0, RunCli('branch', ['deletion-fixture', 'HEAD~1']),
      'Create a reference to an ancestor of HEAD', PassedTests, TotalTests);
    AssertEquals(0, RunCli('branch', ['--delete', 'deletion-fixture']),
      'Branch deletion accepts an already merged ancestor', PassedTests, TotalTests);

    { 11. anvil log }
    Code := RunCli('log', ['--oneline']);
    AssertEquals(0, Code, 'anvil log --oneline succeeds', PassedTests, TotalTests);
    CapturePath := JoinPaths(TestDir, '.anvil/cli-test-output');
    LogOutput := CaptureCliOutput('log', ['--max-count=1'], CapturePath, Code);
    AssertTrue((Code = 0) and (Pos('    feat(utils): add logger utility' + LineEnding + LineEnding +
      '    Keep diagnostics in one place.' + LineEnding + '    Preserve the original line order.' + LineEnding,
      LogOutput) > 0), 'Default log includes all message lines and the paragraph break', PassedTests, TotalTests);
    LogOutput := CaptureCliOutput('log', ['--oneline', '--max-count=1'], CapturePath, Code);
    AssertTrue((Code = 0) and (Pos('feat(utils): add logger utility' + LineEnding, LogOutput) > 0) and
      (Pos('Keep diagnostics in one place.', LogOutput) = 0), 'One-line log still prints only the subject',
      PassedTests, TotalTests);
    AssertEquals(0, RunCli('log', ['--oneline', '--max-count', '1']), 'Long max-count value is not treated as the log revision', PassedTests, TotalTests);
    AssertEquals(1, RunCli('log', ['--max-count']), 'log requires a commit limit value', PassedTests, TotalTests);

    AssertEquals(0, RunCli('rev-list', ['--max-count', '1']), 'rev-list accepts the separated count option with default HEAD', PassedTests, TotalTests);
    AssertEquals(1, RunCli('rev-list', ['--max-count=invalid']), 'rev-list rejects an invalid commit limit', PassedTests, TotalTests);
    AssertEquals(1, RunCli('rev-list', ['missing-revision']), 'rev-list rejects an unresolved explicit revision', PassedTests, TotalTests);
    AssertEquals(1, RunCli('rev-list', ['missing-revision..HEAD']), 'rev-list rejects an unresolved explicit range', PassedTests, TotalTests);

    AssertEquals(0, RunCli('cat-file', ['-t', 'HEAD']), 'cat-file type mode retains its object argument', PassedTests, TotalTests);
    AssertEquals(0, RunCli('cat-file', ['-p', 'HEAD']), 'cat-file pretty mode retains its object argument', PassedTests, TotalTests);
    Odb := TObjectDatabase.Create(JoinPaths(TestDir, '.anvil/objects'));
    try
      BinaryBlobObjectId := Odb.WriteObjectRaw(otBlob, PChar(BinaryBlob), Length(BinaryBlob));
      BinaryBlobId := ObjectIdToHex(BinaryBlobObjectId);
      EmptyBlobId := ObjectIdToHex(Odb.WriteObjectRaw(otBlob, nil, 0));
      EmptyTreeId := Odb.WriteObjectRaw(otTree, nil, 0);
      RefMgr := TRefManager.Create(JoinPaths(TestDir, '.anvil'));
      try
        if not RefMgr.Resolve('HEAD', HeadId) then
          raise Exception.Create('Failed to resolve test repository HEAD');
      finally
        RefMgr.Free;
      end;
      Tree := TTreeObject.Create;
      try
        Tree.AddEntry(fmDirectory, 'empty', EmptyTreeId);
        Tree.AddEntry(fmRegular, 'payload.bin', BinaryBlobObjectId);
        Tree.AddEntry(fmGitLink, 'submodule', HeadId);
        ListingTreeId := ObjectIdToHex(Odb.WriteObject(Tree));
      finally
        Tree.Free;
      end;
    finally
      Odb.Free;
    end;
    CapturePath := JoinPaths(TestDir, '.anvil/cli-test-output');
    AssertEquals(1, RunCli('commit-tree', [BinaryBlobId, '-m', 'invalid tree']),
      'commit-tree rejects a blob as the root tree', PassedTests, TotalTests);
    AssertEquals(1, RunCli('commit-tree', [ListingTreeId, '-p', BinaryBlobId, '-m', 'invalid parent']),
      'commit-tree rejects a blob as a parent', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit-tree', [ListingTreeId, '-p', 'HEAD', '-m', 'valid raw commit']),
      'commit-tree accepts an existing tree and commit parent', PassedTests, TotalTests);
    AssertEquals(1, RunCli('commit-tree', [ListingTreeId, '-m', 'missing parent', '-p']),
      'commit-tree requires a revision after the parent option', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit-tree', [ListingTreeId, '-m', '-p', '-p', 'HEAD']),
      'commit-tree accepts a flag-shaped message before a parent option', PassedTests, TotalTests);
    AssertCliOutput('rev-parse', ['HEAD'], CapturePath, ObjectIdToHex(HeadId) + LineEnding,
      'commit-tree leaves HEAD unchanged', PassedTests, TotalTests);
    AssertCliOutput('rev-parse', ['--verify', 'HEAD'], CapturePath, ObjectIdToHex(HeadId) + LineEnding,
      'Verify prints the resolved revision', PassedTests, TotalTests);
    AssertCliOutput('rev-parse', ['--verify', '--quiet'], CapturePath, '',
      'Verify requires a revision', PassedTests, TotalTests, 1);
    AssertCliOutput('rev-parse', ['--verify', '-q', 'HEAD', 'HEAD'], CapturePath, '',
      'Verify rejects multiple revisions without printing a partial result', PassedTests, TotalTests, 1);
    AssertCliOutput('rev-parse', ['--verify', '--quiet', 'missing-revision'], CapturePath, '',
      'Quiet verify fails for an unknown revision', PassedTests, TotalTests, 1);
    AssertCliOutput('rev-parse', ['--verify', '--end-of-options', 'HEAD'], CapturePath,
      ObjectIdToHex(HeadId) + LineEnding, 'Verify accepts a revision after the end of options', PassedTests, TotalTests);
    AssertCliOutput('rev-parse', ['--verify', '-q', '--end-of-options', 'HEAD', '--unknown-revision'],
      CapturePath, '', 'Verify counts dash-prefixed arguments after the end of options', PassedTests, TotalTests, 1);
    AssertCliOutput('rev-list', ['-n', '-1', 'HEAD~1..HEAD'], CapturePath,
      ObjectIdToHex(HeadId) + LineEnding, 'rev-list treats a negative limit as unlimited', PassedTests, TotalTests);
    AssertCliOutput('rev-list', ['HEAD', '^HEAD~1'], CapturePath, ObjectIdToHex(HeadId) + LineEnding,
      'rev-list accepts a leading caret to hide a commit and its ancestors', PassedTests, TotalTests);
    AssertCliOutput('rev-list', ['HEAD', '^HEAD'], CapturePath, '',
      'Explicit exclusion can remove every commit from the walk', PassedTests, TotalTests);
    AssertCliOutput('rev-list', ['HEAD~1...HEAD'], CapturePath,
      ObjectIdToHex(HeadId) + LineEnding, 'Symmetric history excludes the shared ancestor', PassedTests, TotalTests);
    AssertCliOutput('rev-list', ['HEAD...HEAD'], CapturePath, '',
      'Symmetric history of identical revisions is empty', PassedTests, TotalTests);
    AssertEquals(1, RunCli('rev-list', ['--max-count=0', BinaryBlobId + '...HEAD']),
      'Symmetric history rejects a non-commit endpoint', PassedTests, TotalTests);
    AssertEquals(1, RunCli('rev-list', ['--max-count=0', BinaryBlobId]),
      'Revision listing validates explicit commits even with a zero limit', PassedTests, TotalTests);
    AssertEquals(1, RunCli('rev-list', ['--max-count=0', BinaryBlobId + '..HEAD']),
      'Two-dot history rejects an excluded endpoint that is not a commit', PassedTests, TotalTests);
    AssertEquals(1, RunCli('log', ['--graph', '--max-count=0', BinaryBlobId]),
      'Graph log rejects a non-commit start even with a zero limit', PassedTests, TotalTests);
    AssertCliOutput('rev-list', ['--max-count=0'], CapturePath, '',
      'rev-list emits nothing with a zero limit', PassedTests, TotalTests);
    AssertCliOutput('rev-list', ['--count', 'HEAD~1..HEAD'], CapturePath, '1' + LineEnding,
      'rev-list counts commits in a range without printing object IDs', PassedTests, TotalTests);
    AssertCliOutput('rev-list', ['--count', '--max-count=0', 'HEAD'], CapturePath, '0' + LineEnding,
      'rev-list count prints zero with a zero limit', PassedTests, TotalTests);
    AssertCliOutput('log', ['--graph', '--max-count=0'], CapturePath, '',
      'log graph emits nothing with a zero limit', PassedTests, TotalTests);
    AssertEquals(1, RunCli('diff', [BinaryBlobId, BinaryBlobId]),
      'Tree diff rejects non-tree operands', PassedTests, TotalTests);
    AssertCliOutput('diff', ['HEAD', 'HEAD'], CapturePath, '',
      'Tree diff compares two commit revisions', PassedTests, TotalTests);
    AssertCliOutput('diff', [ListingTreeId, ListingTreeId], CapturePath, '',
      'Tree diff also accepts explicit tree IDs', PassedTests, TotalTests);
    AssertEquals(1, RunCli('branch', ['noncommit-fixture', BinaryBlobId]),
      'Branch creation rejects a blob as the start revision', PassedTests, TotalTests);
    AssertTrue(not FileExists(JoinPaths(TestDir, '.anvil/refs/heads/noncommit-fixture')),
      'Refusing a non-commit start leaves no branch reference', PassedTests, TotalTests);
    DiffPath := JoinPaths(TestDir, 'diff-fixture.txt');
    SavedIndex := ReadEntireFileString(JoinPaths(TestDir, '.anvil/index'));
    try
      WriteEntireFileString(DiffPath, 'alpha'#10);
      if RunCli('add', ['diff-fixture.txt']) <> 0 then
        raise Exception.Create('Failed to stage the diff fixture');
      AssertCliOutput('diff', ['--cached'], CapturePath,
        'diff --git a/diff-fixture.txt b/diff-fixture.txt'#10'new file mode 100644'#10 +
        'index 0000000..4a58007'#10'--- /dev/null'#10'+++ b/diff-fixture.txt'#10'@@ -0,0 +1,1 @@'#10'+alpha'#10,
        'Staged diff does not insert an extra line after a final newline', PassedTests, TotalTests);
      WriteEntireFileString(DiffPath, 'alpha');
      if RunCli('add', ['diff-fixture.txt']) <> 0 then
        raise Exception.Create('Failed to restage the diff fixture');
      AssertCliOutput('diff', ['--cached'], CapturePath,
        'diff --git a/diff-fixture.txt b/diff-fixture.txt'#10'new file mode 100644'#10 +
        'index 0000000..7e74e68'#10'--- /dev/null'#10'+++ b/diff-fixture.txt'#10'@@ -0,0 +1,1 @@'#10 +
        '+alpha'#10'\ No newline at end of file'#10,
        'Staged diff records a missing final newline', PassedTests, TotalTests);
      AssertCliOutput('diff', [], CapturePath, '', 'Worktree diff ignores unchanged staged content',
        PassedTests, TotalTests);
      DiffIndex := ReadEntireFileString(JoinPaths(TestDir, '.anvil/index'));
      WriteEntireFileString(DiffPath, 'beta'#10);
      AssertCliOutput('diff', [], CapturePath,
        'diff --git a/diff-fixture.txt b/diff-fixture.txt'#10'index 7e74e68..65b2df8 100644'#10 +
        '--- a/diff-fixture.txt'#10'+++ b/diff-fixture.txt'#10'@@ -1,1 +1,1 @@'#10 +
        '-alpha'#10'\ No newline at end of file'#10'+beta'#10,
        'Worktree diff reports the updated blob ID without staging the file', PassedTests, TotalTests);
      if not DeleteFile(DiffPath) then
        raise Exception.Create('Failed to remove the worktree diff fixture');
      AssertCliOutput('diff', [], CapturePath,
        'diff --git a/diff-fixture.txt b/diff-fixture.txt'#10'deleted file mode 100644'#10 +
        'index 7e74e68..0000000'#10'--- a/diff-fixture.txt'#10'+++ /dev/null'#10'@@ -1,1 +0,0 @@'#10 +
        '-alpha'#10'\ No newline at end of file'#10,
        'Worktree diff reports a tracked path removed from disk', PassedTests, TotalTests);
      AssertTrue(DiffIndex = ReadEntireFileString(JoinPaths(TestDir, '.anvil/index')),
        'Worktree diff leaves the staged file untouched', PassedTests, TotalTests);
    finally
      WriteEntireFileString(JoinPaths(TestDir, '.anvil/index'), SavedIndex);
      DeleteFile(DiffPath);
    end;
    AssertCliOutput('cat-file', [BinaryBlobId], CapturePath, BinaryBlob,
      'cat-file raw mode preserves binary blob bytes', PassedTests, TotalTests);
    AssertCliOutput('cat-file', ['-p', BinaryBlobId], CapturePath, BinaryBlob,
      'cat-file pretty mode preserves binary blob bytes', PassedTests, TotalTests);
    AssertCliOutput('cat-file', ['-p', EmptyBlobId], CapturePath, '',
      'cat-file pretty mode emits zero bytes for an empty blob', PassedTests, TotalTests);
    AssertCliOutput('cat-file', ['-e', 'HEAD'], CapturePath, '',
      'cat-file existence mode succeeds silently for a commit', PassedTests, TotalTests);
    AssertCliOutput('cat-file', ['-e', BinaryBlobId], CapturePath, '',
      'cat-file existence mode succeeds silently for a blob', PassedTests, TotalTests);
    AssertEquals(1, RunCli('cat-file', ['-e', StringOfChar('8', 40)]),
      'cat-file existence mode reports a missing object through its status', PassedTests, TotalTests);
    AssertEquals(1, RunCli('cat-file', ['-e', '-p', 'HEAD']),
      'cat-file existence mode rejects a second output mode', PassedTests, TotalTests);

    AssertEquals(1, RunCli('ls-tree', [BinaryBlobId]), 'ls-tree rejects a blob as a non-tree object', PassedTests, TotalTests);
    SavedIndex := ReadEntireFileString(JoinPaths(TestDir, '.anvil/index'));
    AssertEquals(1, RunCli('read-tree', [BinaryBlobId]), 'read-tree rejects a blob as a non-tree object', PassedTests, TotalTests);
    AssertTrue(SavedIndex = ReadEntireFileString(JoinPaths(TestDir, '.anvil/index')),
      'read-tree leaves the staged index on disk unchanged when given a blob', PassedTests, TotalTests);
    AssertEquals(0, RunCli('ls-tree', ['HEAD']), 'ls-tree accepts a commit', PassedTests, TotalTests);
    TreeListing := '040000 tree ' + ObjectIdToHex(EmptyTreeId) + #9'empty' + LineEnding +
      '100644 blob ' + BinaryBlobId + #9'payload.bin' + LineEnding +
      '160000 commit ' + ObjectIdToHex(HeadId) + #9'submodule' + LineEnding;
    AssertCliOutput('ls-tree', [ListingTreeId], CapturePath, TreeListing,
      'ls-tree prints Git-compatible tree entries', PassedTests, TotalTests);
    AssertCliOutput('cat-file', ['-p', ListingTreeId], CapturePath, TreeListing,
      'cat-file pretty mode prints Git-compatible tree entries', PassedTests, TotalTests);
    DeleteFile(CapturePath);

    { 12. anvil tag v1.0.0 }
    Code := RunCli('tag', ['v1.0.0']);
    AssertEquals(0, Code, 'anvil tag v1.0.0 creates tag', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/refs/tags/v1.0.0')), 'refs/tags/v1.0.0 created', PassedTests, TotalTests);

    { 13. anvil blame app.pas }
    Code := RunCli('blame', ['app.pas']);
    AssertEquals(0, Code, 'anvil blame app.pas succeeds', PassedTests, TotalTests);

    { 14. anvil gc }
    Code := RunCli('gc', []);
    AssertEquals(0, Code, 'anvil gc repacks loose objects', PassedTests, TotalTests);

    { A failed packed-ref transaction must not be reported as a deletion. }
    RefMgr := TRefManager.Create(JoinPaths(TestDir, '.anvil'));
    try
      RefMgr.PackReferences;
    finally
      RefMgr.Free;
    end;
    WriteEntireFileString(JoinPaths(TestDir, '.anvil/packed-refs.lock'), 'other writer');
    try
      Code := RunCli('branch', ['-D', 'feature']);
      AssertTrue(Code <> 0, 'Branch deletion reports a blocked packed-ref transaction', PassedTests, TotalTests);
      AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/refs/heads/feature')), 'Failed branch deletion preserves the branch', PassedTests, TotalTests);
      Code := RunCli('tag', ['-d', 'v1.0.0']);
      AssertTrue(Code <> 0, 'Tag deletion reports a blocked packed-ref transaction', PassedTests, TotalTests);
      AssertTrue(FileExists(JoinPaths(TestDir, '.anvil/refs/tags/v1.0.0')), 'Failed tag deletion preserves the tag', PassedTests, TotalTests);
      AssertTrue(ReadEntireFileString(JoinPaths(TestDir, '.anvil/packed-refs.lock')) = 'other writer', 'Failed deletions preserve another writer lock', PassedTests, TotalTests);
    finally
      DeleteFile(JoinPaths(TestDir, '.anvil/packed-refs.lock'));
    end;

    { 15. anvil fsck }
    Code := RunCli('fsck', []);
    AssertEquals(0, Code, 'anvil fsck verifies repository integrity', PassedTests, TotalTests);

    { Introduce an incomplete tree after the healthy repository check. }
    Odb := TObjectDatabase.Create(JoinPaths(TestDir, '.anvil/objects'));
    try
      Tree := TTreeObject.Create;
      try
        MissingTreeId := HexToObjectId(StringOfChar('1', 40));
        Tree.AddEntry(fmDirectory, 'missing', MissingTreeId);
        IncompleteTreeId := ObjectIdToHex(Odb.WriteObject(Tree));
      finally
        Tree.Free;
      end;
    finally
      Odb.Free;
    end;
    AssertCliOutput('ls-tree', [IncompleteTreeId], CapturePath,
      '040000 tree ' + ObjectIdToHex(MissingTreeId) + #9'missing' + LineEnding,
      'ls-tree lists a subtree reference without following it by default', PassedTests, TotalTests);
    AssertEquals(1, RunCli('ls-tree', ['-r', IncompleteTreeId]),
      'ls-tree reports a missing subtree during recursion', PassedTests, TotalTests);
    DeleteFile(CapturePath);

    { 16. A dot pathspec is scoped to the current directory, not the repository root. }
    EnsureDirectoryExists(JoinPaths(TestDir, 'nested'));
    WriteEntireFileString(JoinPaths(TestDir, 'nested/scoped.txt'), 'nested content'#10);
    WriteEntireFileString(JoinPaths(TestDir, 'root-only.txt'), 'keep untracked'#10);
    SetCurrentDir(JoinPaths(TestDir, 'nested'));
    Code := RunCli('add', ['.']);
    AssertEquals(0, Code, 'anvil add . succeeds from a subdirectory', PassedTests, TotalTests);
    Index := TIndex.Create(JoinPaths(TestDir, '.anvil/index'));
    try
      AssertTrue(Index.Find('nested/scoped.txt', 0, Entry), 'Subdirectory file is staged with its repository-relative path', PassedTests, TotalTests);
      AssertTrue(not Index.Find('root-only.txt', 0, Entry), 'anvil add . leaves files outside the current directory unstaged', PassedTests, TotalTests);
    finally
      Index.Free;
    end;

    { 17. Reject outside paths before persisting any staging changes. }
    BoundaryDir := JoinPaths(TestDir, 'boundary');
    EnsureDirectoryExists(BoundaryDir);
    EnsureDirectoryExists(JoinPaths(TestDir, 'boundary-other'));
    WriteEntireFileString(JoinPaths(TestDir, 'boundary-other/outside.txt'), 'outside sentinel'#10);
    SetCurrentDir(BoundaryDir);
    AssertEquals(0, RunCli('init', []), 'Initialize a separate repository for staging boundary checks', PassedTests, TotalTests);
    AssertEquals(1, RunCli('commit', ['-m', 'empty initial attempt']),
      'An empty initial commit still requires staged content', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'inside.txt'), 'inside content'#10);
    AssertEquals(0, RunCli('add', ['inside.txt']), 'A file inside the repository can be staged', PassedTests, TotalTests);
    SavedIndex := ReadEntireFileString(JoinPaths(BoundaryDir, '.anvil/index'));

    Code := RunCli('add', ['../root-only.txt']);
    AssertTrue(Code <> 0, 'Reject a parent-relative file outside the repository', PassedTests, TotalTests);
    AssertTrue(ReadEntireFileString(JoinPaths(BoundaryDir, '.anvil/index')) = SavedIndex, 'Rejected parent path leaves the saved index unchanged', PassedTests, TotalTests);

    Code := RunCli('add', [JoinPaths(TestDir, 'root-only.txt')]);
    AssertTrue(Code <> 0, 'Reject an absolute file outside the repository', PassedTests, TotalTests);
    AssertTrue(ReadEntireFileString(JoinPaths(BoundaryDir, '.anvil/index')) = SavedIndex, 'Rejected absolute path leaves the saved index unchanged', PassedTests, TotalTests);

    Code := RunCli('add', ['../boundary-other']);
    AssertTrue(Code <> 0, 'A sibling sharing the repository name prefix is outside the repository', PassedTests, TotalTests);
    AssertTrue(ReadEntireFileString(JoinPaths(BoundaryDir, '.anvil/index')) = SavedIndex, 'Rejected sibling directory leaves the saved index unchanged', PassedTests, TotalTests);

    AssertEquals(0, RunCli('commit', ['-m', 'track one file']), 'Commit the only staged file', PassedTests, TotalTests);
    CommitBefore := ReadEntireFileString(JoinPaths(BoundaryDir, '.anvil/refs/heads/main'));
    AssertEquals(0, RunCli('rm', ['inside.txt']), 'Stage deletion of the only tracked file', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'delete the last file']),
      'Commit accepts a deletion that leaves an empty index', PassedTests, TotalTests);
    AssertTrue(CommitBefore <> ReadEntireFileString(JoinPaths(BoundaryDir, '.anvil/refs/heads/main')),
      'Committing the last deletion advances HEAD', PassedTests, TotalTests);
    CapturePath := JoinPaths(BoundaryDir, '.anvil/last-file-test-output');
    AssertCliOutput('ls-tree', ['HEAD'], CapturePath, '',
      'The deletion commit records an empty tree', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'inside.txt'), 'another tracked file'#10);
    AssertEquals(0, RunCli('add', ['inside.txt']), 'Stage a file for explicit deletion coverage', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'restore the file']), 'Track the explicit deletion fixture', PassedTests, TotalTests);
    if not DeleteFile(JoinPaths(BoundaryDir, 'inside.txt')) then
      raise Exception.Create('Could not delete the explicit add fixture');
    AssertEquals(0, RunCli('add', ['inside.txt']), 'An explicitly named missing tracked file stages its deletion',
      PassedTests, TotalTests);
    Index := TIndex.Create(JoinPaths(BoundaryDir, '.anvil/index'));
    try
      AssertTrue(not Index.FindAny('inside.txt', Entry), 'Staging the deletion removes the index entry',
        PassedTests, TotalTests);
    finally
      Index.Free;
    end;
    AssertEquals(1, RunCli('add', ['never-tracked.txt']), 'An untracked missing path still reports an error',
      PassedTests, TotalTests);

    EnsureDirectoryExists(JoinPaths(BoundaryDir, 'scoped-add'));
    EnsureDirectoryExists(JoinPaths(BoundaryDir, 'scoped-add-other'));
    WriteEntireFileString(JoinPaths(BoundaryDir, 'scoped-add/first.txt'), 'inside the scope'#10);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'scoped-add-other/second.txt'), 'outside the scope'#10);
    AssertEquals(0, RunCli('add', ['scoped-add/first.txt', 'scoped-add-other/second.txt']),
      'Stage files in the two sibling directories', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'track siblings']), 'Commit the two sibling fixtures', PassedTests, TotalTests);
    if not DeleteFile(JoinPaths(BoundaryDir, 'scoped-add/first.txt')) or
       not DeleteFile(JoinPaths(BoundaryDir, 'scoped-add-other/second.txt')) then
      raise Exception.Create('Could not delete the directory add fixtures');
    SetCurrentDir(JoinPaths(BoundaryDir, 'scoped-add'));
    AssertEquals(0, RunCli('add', ['.']), 'Add accepts a directory with only tracked deletions', PassedTests, TotalTests);
    Index := TIndex.Create(JoinPaths(BoundaryDir, '.anvil/index'));
    try
      AssertTrue(not Index.FindAny('scoped-add/first.txt', Entry), 'Directory add stages its missing tracked file',
        PassedTests, TotalTests);
      AssertTrue(Index.FindAny('scoped-add-other/second.txt', Entry), 'Directory add leaves a sibling deletion unstaged',
        PassedTests, TotalTests);
    finally
      Index.Free;
      SetCurrentDir(BoundaryDir);
    end;

    EnsureDirectoryExists(JoinPaths(BoundaryDir, 'ignored-add'));
    WriteEntireFileString(JoinPaths(BoundaryDir, 'ignored-add/kept.txt'), 'before'#10);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'explicit-ignored.txt'), 'before'#10);
    AssertEquals(0, RunCli('add', ['ignored-add/kept.txt', 'explicit-ignored.txt']),
      'Track files before adding ignore rules', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'track ignore fixtures']),
      'Commit the ignore fixtures', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(BoundaryDir, '.gitignore'), 'ignored-add/'#10'explicit-ignored.txt'#10'root-force.txt'#10);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'explicit-ignored.txt'), IgnoredUpdate);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'ignored-add/kept.txt'), IgnoredUpdate);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'ignored-add/new.txt'), 'untracked'#10);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'root-force.txt'), 'also ignored'#10);
    AssertEquals(0, RunCli('add', ['explicit-ignored.txt']), 'Add accepts a tracked path matching an ignore rule',
      PassedTests, TotalTests);
    BinaryBlobObjectId := HashGitObject(otBlob, PChar(IgnoredUpdate), Length(IgnoredUpdate));
    Index := TIndex.Create(JoinPaths(BoundaryDir, '.anvil/index'));
    try
      AssertTrue(Index.FindAny('explicit-ignored.txt', Entry) and ObjectIdEqual(Entry.Id, BinaryBlobObjectId),
        'Add stages new content at the explicitly named tracked and ignored path', PassedTests, TotalTests);
    finally
      Index.Free;
    end;
    AssertEquals(0, RunCli('add', ['.']), 'Add accepts a directory containing ignored paths', PassedTests, TotalTests);
    Index := TIndex.Create(JoinPaths(BoundaryDir, '.anvil/index'));
    try
      AssertTrue(Index.FindAny('ignored-add/kept.txt', Entry) and ObjectIdEqual(Entry.Id, BinaryBlobObjectId),
        'Directory add stages tracked edits under an ignored directory', PassedTests, TotalTests);
      AssertTrue(not Index.FindAny('ignored-add/new.txt', Entry), 'Directory add leaves untracked ignored files unstaged',
        PassedTests, TotalTests);
    finally
      Index.Free;
    end;
    AssertEquals(0, RunCli('add', ['-f', 'root-force.txt']), 'Force-add accepts an ignored file',
      PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'ignored-add/second-new.txt'), 'force added'#10);
    AssertEquals(0, RunCli('add', ['--force', 'ignored-add']), 'Force-add accepts an ignored directory',
      PassedTests, TotalTests);
    Index := TIndex.Create(JoinPaths(BoundaryDir, '.anvil/index'));
    try
      AssertTrue(Index.FindAny('root-force.txt', Entry), 'Force-add stages the ignored file', PassedTests, TotalTests);
      AssertTrue(Index.FindAny('ignored-add/second-new.txt', Entry), 'Force-add visits ignored directory descendants',
        PassedTests, TotalTests);
    finally
      Index.Free;
    end;

    EnsureDirectoryExists(JoinPaths(BoundaryDir, 'nested-blame'));
    WriteEntireFileString(JoinPaths(BoundaryDir, 'nested-blame/nested.txt'), 'subdirectory blame fixture'#10);
    AssertEquals(0, RunCli('add', ['nested-blame/nested.txt']), 'Stage a nested blame fixture', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'track nested blame fixture']),
      'Commit the nested blame fixture', PassedTests, TotalTests);
    SetCurrentDir(JoinPaths(BoundaryDir, 'nested-blame'));
    AssertEquals(0, RunCli('blame', ['nested.txt']), 'Blame resolves a bare filename from the current subdirectory',
      PassedTests, TotalTests);
    AssertEquals(0, RunCli('blame', [JoinPaths(GetCurrentDir, 'nested.txt')]),
      'Blame still accepts the absolute path inside the worktree', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(GetCurrentDir, 'empty.txt'), '');
    AssertEquals(0, RunCli('add', ['empty.txt']), 'Stage an empty blame fixture', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'track empty blame fixture']),
      'Commit the empty blame fixture', PassedTests, TotalTests);
    CapturePath := JoinPaths(BoundaryDir, '.anvil/last-file-test-output');
    AssertCliOutput('blame', ['empty.txt'], CapturePath, '',
      'Blame succeeds without output for a tracked empty file', PassedTests, TotalTests);
    AssertCliOutput('blame', ['missing.txt'], CapturePath, '',
      'Blame still fails for a missing file', PassedTests, TotalTests, 1);

    SetCurrentDir(BoundaryDir);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'explicit-ignored.txt'), 'staged edit'#10);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'status-added.txt'), 'staged new file'#10);
    AssertEquals(0, RunCli('add', ['explicit-ignored.txt', 'status-added.txt']),
      'Stage an addition and a modification for short status', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'explicit-ignored.txt'), 'further working edit'#10);
    if not DeleteFile(JoinPaths(BoundaryDir, 'status-added.txt')) then
      raise Exception.Create('Could not remove the newly staged status fixture');
    AssertCliOutput('status', ['--short'], CapturePath,
      'AD status-added.txt' + LineEnding + 'MM explicit-ignored.txt' + LineEnding,
      'Short status puts both change codes on one line per tracked path', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(BoundaryDir, '.gitignore'),
      ReadEntireFileString(JoinPaths(BoundaryDir, '.gitignore')) + 'literal-excluded.txt'#10);
    WriteEntireFileString(JoinPaths(BoundaryDir, '--force'), 'a literal filename'#10);
    WriteEntireFileString(JoinPaths(BoundaryDir, 'literal-excluded.txt'), 'ignored by default'#10);
    AssertEquals(0, RunCli('add', ['--', '--force']), 'Add can target a flag-shaped filename directly',
      PassedTests, TotalTests);
    AssertEquals(0, RunCli('add', ['--', '--force', '.']), 'Add accepts literal operands after the separator',
      PassedTests, TotalTests);
    Index := TIndex.Create(JoinPaths(BoundaryDir, '.anvil/index'));
    try
      AssertTrue(Index.FindAny('--force', Entry), 'Add stages a flag-shaped filename after the separator',
        PassedTests, TotalTests);
      AssertTrue(not Index.FindAny('literal-excluded.txt', Entry),
        'A literal force filename does not change ignore processing', PassedTests, TotalTests);
    finally
      Index.Free;
    end;


    { Executable files and symlinks keep their Git modes through add and checkout. }
    ModeDir := JoinPaths(TestDir, 'mode-roundtrip');
    EnsureDirectoryExists(ModeDir);
    SetCurrentDir(ModeDir);
    AssertEquals(0, RunCli('init', []), 'init mode roundtrip repository', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(ModeDir, 'run.sh'), '#!/bin/sh'#10'echo hi'#10);
    fpChmod(PChar(JoinPaths(ModeDir, 'run.sh')), &755);
    WriteEntireFileString(JoinPaths(ModeDir, 'plain.txt'), 'plain'#10);
    fpSymlink('plain.txt', PChar(JoinPaths(ModeDir, 'link.txt')));
    fpSymlink('missing', PChar(JoinPaths(ModeDir, 'dangling')));
    AssertEquals(0, RunCli('add', ['.']), 'add stages executable files and symlinks', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'modes']), 'commit records executable files and symlinks', PassedTests, TotalTests);
    TreeListing := CaptureCliOutput('ls-tree', ['-r', 'HEAD'], JoinPaths(TestDir, 'mode-tree.txt'), Code);
    AssertEquals(0, Code, 'ls-tree lists committed modes', PassedTests, TotalTests);
    AssertTrue(Pos('100755 blob ', TreeListing) > 0, 'executable file is stored as 100755', PassedTests, TotalTests);
    AssertTrue(Pos('120000 blob ', TreeListing) > 0, 'symlink is stored as 120000', PassedTests, TotalTests);
    AssertTrue(Pos(#9'dangling', TreeListing) > 0, 'add . stages a dangling symlink', PassedTests, TotalTests);
    AssertTrue(Pos(#9'link.txt', TreeListing) > 0, 'add . stages a symlink to a file', PassedTests, TotalTests);
    DeleteFile(JoinPaths(ModeDir, 'run.sh'));
    DeleteFile(JoinPaths(ModeDir, 'plain.txt'));
    DeleteFile(JoinPaths(ModeDir, 'link.txt'));
    DeleteFile(JoinPaths(ModeDir, 'dangling'));
    AssertEquals(0, RunCli('checkout', ['-f', 'main']), 'checkout restores committed modes', PassedTests, TotalTests);
    AssertTrue(PathIsSymlink(JoinPaths(ModeDir, 'link.txt')), 'checkout restores a file symlink', PassedTests, TotalTests);
    AssertTrue(PathIsSymlink(JoinPaths(ModeDir, 'dangling')), 'checkout restores a dangling symlink', PassedTests, TotalTests);
    AssertTrue(WorktreeGitMode(JoinPaths(ModeDir, 'run.sh')) = fmExecutable, 'checkout restores the executable bit', PassedTests, TotalTests);
    StatusText := CaptureCliOutput('status', ['--short'], JoinPaths(TestDir, 'mode-status.txt'), Code);
    AssertEquals(0, Code, 'status succeeds after restoring modes', PassedTests, TotalTests);
    AssertTrue(Trim(StatusText) = '', 'restored executable files and symlinks leave a clean status', PassedTests, TotalTests);
    { A conflicted merge writes markers and the other branch's clean changes. }
    ConflictDir := JoinPaths(TestDir, 'conflict-worktree');
    EnsureDirectoryExists(ConflictDir);
    SetCurrentDir(ConflictDir);
    AssertEquals(0, RunCli('init', []), 'init conflict worktree repository', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(ConflictDir, 'f.txt'), 'base'#10);
    WriteEntireFileString(JoinPaths(ConflictDir, 'drop.txt'), 'gone'#10);
    AssertEquals(0, RunCli('add', ['.']), 'stage conflict base files', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'base']), 'commit conflict base', PassedTests, TotalTests);
    AssertEquals(0, RunCli('checkout', ['-b', 'topic']), 'create topic branch for conflict', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(ConflictDir, 'f.txt'), 'topic'#10);
    WriteEntireFileString(JoinPaths(ConflictDir, 'topic-only.txt'), 'from-topic'#10);
    AssertEquals(0, RunCli('rm', ['drop.txt']), 'topic deletes drop.txt', PassedTests, TotalTests);
    AssertEquals(0, RunCli('add', ['f.txt', 'topic-only.txt']), 'stage topic conflict changes', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'topic']), 'commit topic conflict changes', PassedTests, TotalTests);
    AssertEquals(0, RunCli('checkout', ['main']), 'return to main before conflict merge', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(ConflictDir, 'f.txt'), 'main'#10);
    AssertEquals(0, RunCli('add', ['f.txt']), 'stage main conflict change', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'mainchange']), 'commit main conflict change', PassedTests, TotalTests);
    AssertEquals(1, RunCli('merge', ['topic']), 'conflicted merge exits with failure', PassedTests, TotalTests);
    ConflictText := ReadEntireFileString(JoinPaths(ConflictDir, 'f.txt'));
    AssertTrue(Pos('<<<<<<< HEAD', ConflictText) > 0, 'conflicted merge writes conflict markers', PassedTests, TotalTests);
    AssertTrue(Pos('>>>>>>> topic', ConflictText) > 0, 'conflict markers name the merged branch', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(ConflictDir, 'topic-only.txt')), 'conflicted merge checks out a file added on the other branch', PassedTests, TotalTests);
    AssertTrue(not FileExists(JoinPaths(ConflictDir, 'drop.txt')), 'conflicted merge removes a file deleted on the other branch', PassedTests, TotalTests);
    SetCurrentDir(TestDir);


    { Cherry-pick and rebase conflicts write markers into the working tree. }
    PickDir := JoinPaths(TestDir, 'pick-conflict');
    EnsureDirectoryExists(PickDir);
    SetCurrentDir(PickDir);
    AssertEquals(0, RunCli('init', []), 'init cherry-pick conflict repository', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(PickDir, 'f.txt'), 'base'#10);
    AssertEquals(0, RunCli('add', ['f.txt']), 'stage cherry-pick base', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'base']), 'commit cherry-pick base', PassedTests, TotalTests);
    AssertEquals(0, RunCli('checkout', ['-b', 'topic']), 'create cherry-pick topic', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(PickDir, 'f.txt'), 'topic'#10);
    WriteEntireFileString(JoinPaths(PickDir, 'topic-only.txt'), 'from-topic'#10);
    AssertEquals(0, RunCli('add', ['.']), 'stage cherry-pick topic changes', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'topic']), 'commit cherry-pick topic changes', PassedTests, TotalTests);
    TopicId := Trim(CaptureCliOutput('rev-parse', ['HEAD'], JoinPaths(TestDir, 'topic-id.txt'), Code));
    AssertEquals(0, RunCli('checkout', ['main']), 'return to main before cherry-pick', PassedTests, TotalTests);
    WriteEntireFileString(JoinPaths(PickDir, 'f.txt'), 'main'#10);
    AssertEquals(0, RunCli('add', ['f.txt']), 'stage main cherry-pick change', PassedTests, TotalTests);
    AssertEquals(0, RunCli('commit', ['-m', 'main']), 'commit main cherry-pick change', PassedTests, TotalTests);
    AssertEquals(1, RunCli('cherry-pick', [TopicId]), 'conflicted cherry-pick exits with failure', PassedTests, TotalTests);
    ConflictText := ReadEntireFileString(JoinPaths(PickDir, 'f.txt'));
    AssertTrue(Pos('<<<<<<< HEAD', ConflictText) > 0, 'conflicted cherry-pick writes conflict markers', PassedTests, TotalTests);
    AssertTrue(FileExists(JoinPaths(PickDir, 'topic-only.txt')), 'conflicted cherry-pick checks out a file added by the picked commit', PassedTests, TotalTests);
    SetCurrentDir(TestDir);

  finally
    SetCurrentDir(OriginalDir);
    DeleteDirectoryRecursive(TestDir);
  end;
end;

end.
