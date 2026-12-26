{
  Anvil Version Control Engine
  Copyright (c) 2026 Aneesh Krishna
  All rights reserved.

  Porcelain command: anvil cherry-pick.
  Apply the changes introduced by some existing commits.
  Free Pascal Mode: ObjFPC with LongStrings enabled.
}

unit anvil_cmd_cherry_pick;

{$mode objfpc}{$H+}

interface

uses
  SysUtils, Classes, DateUtils,
  anvil_types, anvil_errors, anvil_hash, anvil_object, anvil_odb,
  anvil_ref, anvil_reflog, anvil_index, anvil_index_entry, anvil_rebase, anvil_checkout,
  anvil_cli_common, anvil_utils;

function RunCmdCherryPick(const Args: TStringArray): Integer;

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


function RunCmdCherryPick(const Args: TStringArray): Integer;
var
  Ctx: TRepoContext;
  PosArgs: TStringArray;
  CommitRev: string;
  SourceCommitId, HeadId: TObjectId;
  HeadRef: TReference;
  CurrentBranch: string;
  RebaseEngine: TRebaseEngine;
  Identity: TIdentity;
  PickRes: TCherryPickResult;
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
      PrintUsage('cherry-pick', '<commit>', 'Apply the changes introduced by some existing commits');
      Exit;
    end;

    CommitRev := PosArgs[0];
    if not ResolveRevision(Ctx, CommitRev, SourceCommitId) then
    begin
      PrintError('fatal: bad revision ''' + CommitRev + '''');
      Exit;
    end;

    if not Ctx.RefMgr.Resolve('HEAD', HeadId) then
    begin
      PrintError('fatal: nothing to cherry-pick onto: current HEAD has no commits');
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

      PickRes := RebaseEngine.CherryPick(SourceCommitId, HeadId);
      Ctx.Index.WriteToFile;

      if PickRes.HasConflict then
      begin
        Writeln('CONFLICT: Could not apply commit ', Copy(ObjectIdToHex(SourceCommitId), 1, 7));
        for I := 0 to Length(PickRes.ConflictedPaths) - 1 do
          Writeln('  ', PickRes.ConflictedPaths[I]);
        PrintError('error: could not apply cherry-pick; resolve conflicts and commit the result');
        UpdateConflictWorktree(Ctx.RepoRoot, Ctx.ODB, Ctx.Index, PreviousPaths, PickRes.ConflictMarkerPaths, PickRes.ConflictMarkerText);
        Exit;
      end;

      if not PickRes.Success then
      begin
        PrintError('error: ' + PickRes.ErrorMessage);
        Exit;
      end;

      { Checkout new commit tree }
      CheckoutMgr := TCheckoutManager.Create(Ctx.RepoRoot, Ctx.GitDir, Ctx.ODB, Ctx.Index, Ctx.RefMgr);
      try
        CheckOptions.Force := True;
        CheckOptions.BranchName := '';
        CheckoutMgr.CheckoutCommit(PickRes.NewCommitId, CheckOptions);
      finally
        CheckoutMgr.Free;
      end;

      Ctx.RefMgr.SetReference(CurrentBranch, PickRes.NewCommitId);

      ReflogMgr := TReflogManager.Create(Ctx.GitDir, Ctx.Algo);
      try
        ReflogMgr.Append(CurrentBranch, HeadId, PickRes.NewCommitId, Identity,
          'cherry-pick: ' + Copy(ObjectIdToHex(SourceCommitId), 1, 7));
      finally
        ReflogMgr.Free;
      end;

      Writeln(Format('[%s %s] Cherry-picked commit %s',
        [CurrentBranch, Copy(ObjectIdToHex(PickRes.NewCommitId), 1, 7),
         Copy(ObjectIdToHex(SourceCommitId), 1, 7)]));
      Result := 0;

    finally
      RebaseEngine.Free;
    end;

  finally
    CloseRepoContext(Ctx);
  end;
end;

end.
