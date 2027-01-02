#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#include <spawn.h>
extern char **environ;

@interface PSListController : UIViewController
- (NSArray *)specifiers;
- (void)setSpecifiers:(NSArray *)s;
@end
@interface PSSpecifier : NSObject
+ (instancetype)preferenceSpecifierNamed:(NSString *)name target:(id)target set:(SEL)set get:(SEL)get detail:(Class)detail cell:(NSInteger)cell edit:(Class)edit;
- (void)setProperty:(id)value forKey:(NSString *)key;
@end
enum { PSGroupCell = 0, PSSwitchCell = 6, PSStaticTextCell = 4 };

@interface ThermalUnlockListController : PSListController
@end
@implementation ThermalUnlockListController
- (NSArray *)specifiers {
    PSSpecifier *group = [PSSpecifier preferenceSpecifierNamed:@"游戏档去温控" target:self set:nil get:nil detail:nil cell:PSGroupCell edit:nil];
    [group setProperty:@"开启后放宽温控阈值（target 105），打游戏不掉亮度、少降频。发热会更厉害，别边充边开。关开关即恢复原厂。" forKey:@"footerText"];
    PSSpecifier *sw = [PSSpecifier preferenceSpecifierNamed:@"游戏档" target:self set:@selector(setEnabled:specifier:) get:@selector(getEnabled:) detail:nil cell:PSSwitchCell edit:nil];
    return @[group, sw];
}
- (id)getEnabled:(PSSpecifier *)s {
    NSDictionary *p = [NSDictionary dictionaryWithContentsOfFile:@"/var/mobile/Library/Preferences/com.xiaoling.thermalunlock.plist"];
    return p[@"enabled"] ?: @NO;
}
- (void)setEnabled:(id)value specifier:(PSSpecifier *)s {
    BOOL on = [value boolValue];
    [@{@"enabled": @(on)} writeToFile:@"/var/mobile/Library/Preferences/com.xiaoling.thermalunlock.plist" atomically:YES];
    const char *args[] = {"/usr/bin/thermalunlock", on ? "on" : "off", NULL};
    pid_t pid; posix_spawn(&pid, args[0], NULL, NULL, (char *const *)args, environ);
    if (pid > 0) { int st; waitpid(pid, &st, 0); }
}
@end
