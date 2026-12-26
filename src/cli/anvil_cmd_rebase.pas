{
  Anvil Version Control Engine
  Copyright (c) 2026 Aneesh Krishna
  All rights reserved.

  Porcelain command: anvil rebase.
  Reapply commits on top of another base tip.
  Free Pascal Mode: ObjFPC with LongStrings enabled.
}

unit anvil_cmd_rebase;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, DateUtils,
  anvil_types, anvil_errors, anvil_hash, anvil_object, anvil_odb,
  anvil_ref, anvil_reflog, anvil_index, anvil_index_entry, anvil_rebase, anvil_checkout,
  anvil_cli_common, anvil_utils;

function RunCmdRebase(const Args: TStringArray): Integer;

implementation

procedure WriteBlobToWorktree(ODB: TObjectDatabase; const FullPath: string; const Id: TObjectId; Mode: TFileMode);
var
  ObjType: TObjectType;
  Data: TByteArray;
begin
  if not ODB.ReadObjectRaw(Id, ObjType, Data) then
    Exit;
  WriteWorktreeEntry(FullPath, Data, Mode);
end;

procedure UpdateConflictWorktree(const RepoRoot: string; ODB: TObjectDatabase; Index: TIndex;
  const PreviousPaths, MarkerPaths, MarkerText: TStringArray);
var
  I, J: Integer;
  Path, FullPath: string;
  Entry, StageEntry: TIndexEntry;
  Found: Boolean;
  Seen: TStringList;
  MarkerIndex: Integer;
  MarkerBytes: TByteArray;
begin
  Seen := TStringList.Create;
  try
    Seen.Sorted := True;
    Seen.Duplicates := dupIgnore;

    for I := 0 to Length(PreviousPaths) - 1 do
    begin
      Path := PreviousPaths[I];
      if not Index.FindAny(Path, Entry) then
      begin
        FullPath := JoinPaths(RepoRoot, Path);
        if PathExistsNoFollow(FullPath) then
          DeleteFile(FullPath);
      end;
    end;

    for I := 0 to Index.Count - 1 do
    begin
      Entry := Index.GetEntry(I);
      Path := Entry.Path;
      if Seen.IndexOf(Path) >= 0 then
        Continue;
      Seen.Add(Path);
      FullPath := JoinPaths(RepoRoot, Path);

      if Index.Find(Path, 0, StageEntry) then
      begin
        WriteBlobToWorktree(ODB, FullPath, StageEntry.Id, StageEntry.Mode);
        Continue;
      end;

      MarkerIndex := -1;
      for J := 0 to Length(MarkerPaths) - 1 do
        if MarkerPaths[J] = Path then
        begin
          MarkerIndex := J;
          Break;
        end;
      if MarkerIndex >= 0 then
      begin
        SetLength(MarkerBytes, Length(MarkerText[MarkerIndex]));
        if Length(MarkerBytes) > 0 then
          Move(MarkerText[MarkerIndex][1], MarkerBytes[0], Length(MarkerBytes));
        WriteWorktreeEntry(FullPath, MarkerBytes, fmRegular);
        Continue;
      end;

      Found := Index.Find(Path, 2, StageEntry);
      if not Found then
        Found := Index.Find(Path, 3, StageEntry);
      if Found then
        WriteBlobToWorktree(ODB, FullPath, StageEntry.Id, StageEntry.Mode);
    end;
  finally
    Seen.Free;
  end;
end;


function RunCmdRebase(const Args: TStringArray): Integer;
var
  Ctx: TRepoContext;
  PosArgs: TStringArray;
  UpstreamName: string;
  UpstreamId, HeadId: TObjectId;
  HeadRef: TReference;
  CurrentBranch: string;
  RebaseEngine: TRebaseEngine;
  Identity: TIdentity;
  RebaseRes: TRebaseResult;
  CheckoutMgr: TCheckoutManager;
  CheckOptions: TCheckoutOptions;
  ReflogMgr: TReflogManager;
  I: Integer;
  PreviousPaths: TStringArray;
  PathIndex: Integer;
begin
  Result := 1;
  if not OpenRepoContext(Ctx) then Exit;
  try
    PosArgs := GetPositionalArgs(Args);
    if Length(PosArgs) = 0 then
    begin
      PrintUsage('rebase', '<upstream>', 'Reapply commits on top of another base tip');
      Exit;
    end;

    UpstreamName := PosArgs[0];
    if not ResolveRevision(Ctx, UpstreamName, UpstreamId) then
    begin
      PrintError('fatal: invalid upstream: ' + UpstreamName);
      Exit;
    end;

    if not Ctx.RefMgr.Resolve('HEAD', HeadId) then
    begin
      PrintError('fatal: nothing to rebase: current HEAD has no commits');
      Exit;
    end;

    HeadRef := Ctx.RefMgr.GetReference('HEAD');
    if (HeadRef <> nil) and (HeadRef.RefType = rtSymbolic) then
      CurrentBranch := HeadRef.SymbolicTarget
    else
      CurrentBranch := 'HEAD';

    Identity := MakeIdentity('Aneesh Krishna', 'aneesh@engine.internal', DateTimeToUnix(Now, False), 0);
    RebaseEngine := TRebaseEngine.Create(Ctx.ODB, Ctx.Index, Identity);
    try
      SetLength(PreviousPaths, Ctx.Index.Count);
      for PathIndex := 0 to Ctx.Index.Count - 1 do
        PreviousPaths[PathIndex] := Ctx.Index.GetEntry(PathIndex).Path;

      RebaseRes := RebaseEngine.RebaseBranch(UpstreamId, HeadId);
      Ctx.Index.WriteToFile;

      if RebaseRes.HasConflict then
      begin
        Writeln('CONFLICT: Could not apply commit ', Copy(ObjectIdToHex(RebaseRes.FailedCommitId), 1, 7));
        for I := 0 to Length(RebaseRes.ConflictedPaths) - 1 do
          Writeln('  ', RebaseRes.ConflictedPaths[I]);
        PrintError('error: could not apply rebase; resolve conflicts and run anvil rebase --continue');
        UpdateConflictWorktree(Ctx.RepoRoot, Ctx.ODB, Ctx.Index, PreviousPaths, RebaseRes.ConflictMarkerPaths, RebaseRes.ConflictMarkerText);
        Exit;
      end;

      if not RebaseRes.Success then
      begin
        PrintError('error: ' + RebaseRes.ErrorMessage);
        Exit;
      end;

      { Checkout new rebased tip }
      CheckoutMgr := TCheckoutManager.Create(Ctx.RepoRoot, Ctx.GitDir, Ctx.ODB, Ctx.Index, Ctx.RefMgr);
      try
        CheckOptions.Force := True;
        CheckOptions.BranchName := '';
        CheckoutMgr.CheckoutCommit(RebaseRes.NewTipCommitId, CheckOptions);
      finally
        CheckoutMgr.Free;
      end;

      Ctx.RefMgr.SetReference(CurrentBranch, RebaseRes.NewTipCommitId);

      ReflogMgr := TReflogManager.Create(Ctx.GitDir, Ctx.Algo);
      try
        ReflogMgr.Append(CurrentBranch, HeadId, RebaseRes.NewTipCommitId, Identity,
          'rebase: fast-forward onto ' + UpstreamName);
      finally
        ReflogMgr.Free;
      end;

      Writeln(Format('Successfully rebased and updated %s (replayed %d commits).',
        [CurrentBranch, RebaseRes.ReplayedCount]));
      Result := 0;

    finally
      RebaseEngine.Free;
    end;

  finally
    CloseRepoContext(Ctx);
  end;
end;

end.
