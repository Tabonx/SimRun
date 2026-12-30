// skill.m — `skyroom skill`.
#import "client.h"
#import "running/running.h"

// A directory holds SkyRoom's skill if its SKILL.md says `name: skyroom` (so `skill install` replaces only its own).
static BOOL IsSkyRoomSkill(NSString *dir) {
  NSString *s = [NSString stringWithContentsOfFile:[dir stringByAppendingPathComponent:@"SKILL.md"] encoding:NSUTF8StringEncoding error:nil];
  return [s hasPrefix:@"---\n"] && [s containsString:@"\nname: skyroom\n"];
}

// `skill`: the agent skill in SkyRoom.app (skills/skyroom in the repo): print it, say where it is, or copy it to where
// coding agents look for skills. A copy doesn't follow SkyRoom's updates, so install says to run it again.
static int Skill(NSMutableDictionary *o, NSMutableArray<NSString *> *rest) {
  NSFileManager *fm = NSFileManager.defaultManager;
  NSString *app = SROwnApp();
  NSString *src = [app stringByAppendingPathComponent:@"Contents/Resources/skills/skyroom"];
  if (!src || !IsSkyRoomSkill(src)) {
    return Fail(@"the skill isn't in %@", app ?: @"SkyRoom.app (not found)");
  }
  NSString *sub = rest.firstObject ?: @"print";

  if ([sub isEqualToString:@"print"] && !o.count) {
    NSString *text = [NSString stringWithContentsOfFile:[src stringByAppendingPathComponent:@"SKILL.md"] encoding:NSUTF8StringEncoding error:nil];
    if (gJSON) {
      PrintJSON(@{ @"path": src, @"text": text });
      return 0;
    }
    fputs(text.UTF8String, stdout);
    Print([NSString stringWithFormat:@"\n(The files linked above are in %@.)", src]);
    return 0;
  }
  if ([sub isEqualToString:@"path"] && !o.count) {
    if (gJSON) {
      PrintJSON(@{ @"path": src });
      return 0;
    }
    Print(src);
    return 0;
  }
  BOOL project = o[@"project"] != nil, forClaude = o[@"claude"] != nil;
  if (![sub isEqualToString:@"install"] || ((project || forClaude) && o[@"dir"])) {
    return Usage();
  }
  // The copy goes where agents look for skills, .agents/skills; --claude links Claude Code's skills to it.
  // ~ from $HOME, as the agents read it. Claude Code's own directory: $CLAUDE_CONFIG_DIR, else ~/.claude
  NSDictionary<NSString *, NSString *> *env = NSProcessInfo.processInfo.environment;
  NSString *home = env[@"HOME"].length ? env[@"HOME"] : NSHomeDirectory();
  NSString *base = project ? fm.currentDirectoryPath : home;
  NSString *skills = o[@"dir"] ? AbsolutePath(o[@"dir"]) : [base stringByAppendingPathComponent:@".agents/skills"];
  NSString *dest = [skills stringByAppendingPathComponent:@"skyroom"], *shown = dest.stringByAbbreviatingWithTildeInPath;
  // attributesOfItemAtPath doesn't follow links: a link (to a checkout's skills/skyroom, say) is the user's to manage
  NSDictionary *attrs = [fm attributesOfItemAtPath:dest error:nil];
  if ([attrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
    return Fail(@"%@ is a symbolic link; leaving it alone", shown);
  }
  if (attrs && !IsSkyRoomSkill(dest)) {
    return Fail(@"%@ exists and isn't SkyRoom's skill; leaving it alone", shown);
  }

  // copy next to it, then swap it in
  NSString *tmp = [skills stringByAppendingPathComponent:@".skyroom.new"];
  NSError *e = nil;
  [fm removeItemAtPath:tmp error:nil];
  if (![fm createDirectoryAtPath:skills withIntermediateDirectories:YES attributes:nil error:&e] || ![fm copyItemAtPath:src toPath:tmp error:&e]) {
    return Fail(@"cannot copy the skill to %@: %@", skills.stringByAbbreviatingWithTildeInPath, e.localizedDescription);
  }
  if ((attrs && ![fm removeItemAtPath:dest error:&e]) || ![fm moveItemAtPath:tmp toPath:dest error:&e]) {
    [fm removeItemAtPath:tmp error:nil];
    return Fail(@"cannot replace %@: %@", shown, e.localizedDescription);
  }
  NSString *done = [NSString stringWithFormat:@"%@ the skyroom skill in %@", attrs ? @"Updated" : @"Installed", shown];

  if (forClaude) {
    // a project's link is relative, so it holds wherever the project is checked out
    NSString *claudeSkills = project ? [base stringByAppendingPathComponent:@".claude/skills"]
                           : [(env[@"CLAUDE_CONFIG_DIR"].length ? AbsolutePath(env[@"CLAUDE_CONFIG_DIR"])
                                                                : [home stringByAppendingPathComponent:@".claude"])
                               stringByAppendingPathComponent:@"skills"];
    NSString *link = [claudeSkills stringByAppendingPathComponent:@"skyroom"], *target = project ? @"../../.agents/skills/skyroom" : dest;
    NSString *linkShown = link.stringByAbbreviatingWithTildeInPath;
    NSDictionary *la = [fm attributesOfItemAtPath:link error:nil];
    BOOL linked = NO;
    if ([la.fileType isEqualToString:NSFileTypeSymbolicLink]) {
      NSString *to = [fm destinationOfSymbolicLinkAtPath:link error:nil] ?: @"";
      NSString *resolved = to.isAbsolutePath ? to : [claudeSkills stringByAppendingPathComponent:to];
      if (![resolved.stringByResolvingSymlinksInPath isEqualToString:dest.stringByResolvingSymlinksInPath]) {
        return Fail(@"%@; %@ is a symbolic link to %@, leaving it alone", done, linkShown, to);
      }
      linked = YES;
    } else if (la && !IsSkyRoomSkill(link)) {
      return Fail(@"%@; %@ exists and isn't SkyRoom's skill, leaving it alone", done, linkShown);
    } else if (la && ![fm removeItemAtPath:link error:&e]) {  // a copy from an earlier install: the link takes its place
      return Fail(@"%@; cannot replace %@: %@", done, linkShown, e.localizedDescription);
    }
    if (!linked && (![fm createDirectoryAtPath:claudeSkills withIntermediateDirectories:YES attributes:nil error:&e] ||
                    ![fm createSymbolicLinkAtPath:link withDestinationPath:target error:&e])) {
      return Fail(@"%@; cannot link %@ to it: %@", done, linkShown, e.localizedDescription);
    }
    done = [done stringByAppendingFormat:@", linked from %@ for Claude Code", linkShown];
  }
  if (gJSON) {
    PrintJSON(@{ @"path": dest, @"updated": @(attrs != nil) });
    return 0;
  }
  Print([done stringByAppendingString:@". Run this again after updating SkyRoom to keep it in step."]);
  return 0;
}
const Command SkillCommand = {
  .name = @"skill",
  .does = @"print or install the skill for coding agents",
  .synopsis = @"[path | install [options]]",
  .help = @"The skill that teaches coding agents to drive apps with skyroom eval: print it, print its directory, or install it for agents in ~/.agents/skills/skyroom.",
  .options = OPTIONS({ @"--project", nil, @"project", @"install it in ./.agents/skills/skyroom" },
                     { @"--dir", @"<dir>", @"dir", @"install it in <dir>/skyroom" },
                     { @"--claude", nil, @"claude", @"also link Claude Code's ~/.claude/skills/skyroom (./.claude/skills/skyroom) to it" }),
  .most = 1,
  .run = Skill,
};
