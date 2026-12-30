//
//  LogViewController.h
//  Cyanide
//
//  Tab host for the live LogTextView ring buffer. Mirrors every printf
//  that the app or in-process tweaks emit, in real time.
//

#import <UIKit/UIKit.h>

@interface LogViewController : UIViewController
@end

// The log screens are dark in either appearance, but the sheet around them is
// not: in light mode its title was black on dark, and where iOS rounds the
// sheet's bottom corners, the light screen behind it showed as a thin line.
// Makes the sheet dark and fills its bottom corners with `bottomColor`. Call
// from viewWillLayoutSubviews; does nothing outside a sheet.
void log_use_dark_sheet(UIViewController *screen, UIColor *bottomColor);
