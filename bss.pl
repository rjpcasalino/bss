#!/usr/bin/env perl

# bss - boring static site generator
# Copyright (C) 2021,2022  Ryan Joseph Patrick Casalino
#
# This program is free software; you can redistribute it and/or modify it under
# the same terms as Perl itself.

# See http://www.perl.com/perl/misc/Artistic.html

use v5.36;
use strict;
use warnings;
use open qw( :std :encoding(UTF-8) );
use Time::HiRes qw(time);

# FIXME
# Template Toolkit is doing something strange
# I was getting these warnings:
# each on anonymous hash will always start from the beginning at /nix/store/longhash-perl5.36.0-Template-Toolkit-3.009/lib/perl5/site_perl/5.36.0/x86_64-linux-thread-multi/Template/Document.pm line 75.
# each on anonymous hash will always start from the beginning at /nix/store/longhash-perl5.36.0-Template-Toolkit-3.009/lib/perl5/site_perl/5.36.0/x86_64-linux-thread-multi/Template/Provider.pm line 376.
# each on anonymous hash will always start from the beginning at /nix/store/longhash-perl5.36.0-Template-Toolkit-3.009/lib/perl5/site_perl/5.36.0/x86_64-linux-thread-multi/Template/Provider.pm line 875.
# each on anonymous hash will always start from the beginning at /nix/store/longhash-perl5.36.0-Template-Toolkit-3.009/lib/perl5/site_perl/5.36.0/x86_64-linux-thread-multi/Template/Provider.pm line 894.
# the syntax below is cobbled together from answers on SO
# see: https://stackoverflow.com/questions/27556539/any-way-to-turn-off-warning-generated-in-use-module-statement-in-perl
# and: https://stackoverflow.com/questions/19490351/how-can-i-suppress-warnings-from-a-perl-function
# note that changing "require" to "use" will make the warning reappear
# also see: https://perldoc.perl.org/functions/use
BEGIN {
    local $SIG{__WARN__} = sub {};
    require Template;
}

use autodie;
use Config::IniFiles;
use Cwd qw(abs_path realpath);
use Data::Dumper;
use File::Find;
use File::Path qw(make_path);
use File::Basename;
use File::Spec::Functions qw(catfile);
use FindBin qw($Bin);
use lib "$Bin/lib";
use Getopt::Long qw(GetOptions);
use IO::File;
use POSIX qw(setsid strftime);
use Pod::Usage qw(pod2usage);
use Text::Markdown qw(markdown);
use IO::Socket;
use Web;
use YAML;

my $script = File::Basename::basename($0);
my $SELF   = catfile( $FindBin::Bin, $script );

my ($cmd)    = @ARGV;
my %opts     = ( server => '', verbose => '', help => '');
my $manifest_ini = "manifest.ini";
my $quit     = 0;
my $MD_EXT_RE = qr/\.[mM](ark)?[dD](own)?$/;
my $build_id  = 0;

# Editor temp/swap files to ignore (vim .swp/.swo/~, emacs #file#/file~, etc.)
my $EDITOR_JUNK_RE = qr/(?:^\..*\.sw[a-p]$|~$|^4913$|^\#.*\#$)/;

$SIG{CHLD} = sub {
    while ( waitpid( -1, POSIX::WNOHANG ) > 0 ) { }
};

$SIG{INT} = sub { say "\nGoodbye!"; $quit++ };

GetOptions(
    \%opts, qw(
      server|s
      verbose|v
      help|h
      )
);

if ( !defined $cmd || $cmd !~ /^[bB]uild$/ ) {
    pod2usage(1);
}

do_build();

sub do_build {

    print "bss: No manifest.ini found!" and exit unless -e $manifest_ini;
    my $ini = Config::IniFiles->new( -file => "manifest.ini" );

    # Parsed manifest (gets passed around...)
    my %manifest = (
        TT_DIR =>
          realpath( $ini->val( "build", "templates_dir" ) // "templates" ),
        SRC => $ini->val( "build", "src" )
          // "src",    # TODO: disallow back/forward slashes
        DEST        => $ini->val( "build", "dest" )        // "_site",
        ENCODING    => $ini->val( "build", "encoding" )    // "UTF-8",
        COLLECTIONS => $ini->val( "build", "collections" ) // undef,
        EXCLUDE => $ini->val( "build",  "exclude" ) // "*.md, templates",
        # Security: EVAL_PERL allows arbitrary Perl in templates; only
        # enable for trusted template sources.
        EVAL_PERL => $ini->val( "build",  "evaluate perl" ) // 0,
        BASE_URL  => $ini->val( "site",   "base_url" )
          // $ini->val( "build", "base_url" ) // "",
        SITE_TITLE => $ini->val( "site",  "title" )
          // $ini->val( "build", "site_title" ) // "",
        SITE_DESC => $ini->val( "site",   "description" )
          // $ini->val( "build", "site_description" ) // "",
        PORT    => $ini->val( "server", "port" )    // "9000",
        HOST    => $ini->val( "server", "host" )    // "localhost"
    );
    $manifest{BASE_URL} =~ s{/+$}{};


    # set template toolkit options
    $manifest{TT_CONFIG}->{INCLUDE_PATH} = $manifest{TT_DIR};
    $manifest{TT_CONFIG}->{ENCODING}     = $manifest{ENCODING};
    $manifest{TT_CONFIG}->{EVAL_PERL}    = $manifest{EVAL_PERL};
    $manifest{TT_CONFIG}->{PLUGINS}      = { Markdown => 'Markdown' };

    my $debug_tt_manifest = Dumper($manifest{TT_CONFIG});

    say qq{
	SRC: $manifest{SRC}
	DEST: $manifest{DEST}
	Excluding: $manifest{EXCLUDE}
	Encoding: $manifest{ENCODING}
	Template Toolkit Config: $debug_tt_manifest
	Server -
	 PORT:$manifest{PORT}
    } if $opts{verbose};

    mkdir( $manifest{DEST} ) unless -e $manifest{DEST};

    # Run the initial build
    run_build(%manifest);

    say "Site created in $manifest{DEST}!";

    if ($opts{server}) {
        set_dev_mode(catfile($manifest{DEST}, '__bss_meta.json'), $manifest{SRC}, $manifest{TT_DIR});
        fork_watcher(%manifest);
        say "Watching $manifest{SRC} for changes...";
        server(%manifest);
    }
}

sub run_build {
    my %manifest    = @_;
    my $start_time = time();

    # Parse collections (re-scanned each build so new files are picked up)
    my @collections =
      defined( $manifest{COLLECTIONS} ) && !ref( $manifest{COLLECTIONS} )
      ? split( /,/, $manifest{COLLECTIONS} )
      : ();
    my %collections       = ();
    my %collection_items  = ();
    my %collection_titles = ();
    my @month_names       = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);
    for my $dir (@collections) {
        $dir =~ s/^\s+|\s+$//g;    # trim whitespace from collection names
        next if exists $collections{$dir};    # skip duplicate collection names
        my %entries_by_name;                  # deduplicate entries (.md wins over .html)
        $collections{$dir}       = [];
        $collection_items{$dir}  = [];
        $collection_titles{$dir} = {};
        my $col_dir = File::Spec->catfile( $manifest{SRC}, $dir );
        next unless -d $col_dir;
        find(
            sub {
                return unless -f $_;
                return if $_ =~ $EDITOR_JUNK_RE;
                my ( $name, $is_md );
                if ( $_ =~ $MD_EXT_RE ) {
                    ( $name = $_ ) =~ s/$MD_EXT_RE/\.html/;
                    $is_md = 1;
                }
                elsif ( $_ =~ /\.html?$/i ) {
                    $name  = $_;
                    $is_md = 0;
                }
                else {
                    return;
                }

                # Prefer Markdown source over leftover/raw .html if both exist
                if ( exists $entries_by_name{$name} ) {
                    return unless $is_md && !$entries_by_name{$name}->{is_md};
                }

                my $yaml = {};
                if ($is_md) {
                    open my $fh, '<', $_;
                    local $/;
                    my $raw = <$fh>;
                    close $fh;
                    if ( defined $raw && $raw =~ /\A---(.+?)---\s*/s ) {
                        my $parsed = eval { Load($1) };
                        $yaml = $parsed if ref($parsed) eq 'HASH';
                    }
                }

                my $fallback_title = $name;
                $fallback_title =~ s/^\d{4}-\d{2}-\d{2}-//;
                $fallback_title =~ s/\.html?$//i;
                $fallback_title =~ s/[-_]+/ /g;

                my $item_title =
                  ( defined $yaml->{title} && length $yaml->{title} )
                  ? $yaml->{title}
                  : $fallback_title;

                my $item_date = $yaml->{date} // '';
                if ( !$item_date && $name =~ /^(\d{4}-\d{2}-\d{2})-/ ) {
                    $item_date = $1;
                }

                my ( $year, $month, $day, $month_short ) = ( '', '', '', '' );
                if ( $item_date =~ /^(\d{4})-(\d{2})-(\d{2})$/ ) {
                    ( $year, $month, $day ) = ( $1, $2, $3 );
                    $month_short = $month_names[ $month - 1 ] // '';
                }

                $entries_by_name{$name} = {
                    is_md => $is_md,
                    item  => {
                        file        => $name,
                        url         => "$dir/$name",
                        title       => $item_title,
                        date        => $item_date,
                        year        => $year,
                        month       => $month,
                        month_short => $month_short,
                        day         => $day,
                        author      => $yaml->{author}      // '',
                        description => $yaml->{description} // '',
                    },
                };
            },
            $col_dir
        );

        my @names = sort keys %entries_by_name;
        $collections{$dir} = \@names;
        for my $n (@names) {
            $collection_titles{$dir}{$n} = $entries_by_name{$n}->{item}->{title};
        }
        my @sorted_items =
          sort {
            ( $b->{date} // '' ) cmp( $a->{date} // '' )
              || $b->{file} cmp $a->{file}
          }
          map { $entries_by_name{$_}->{item} } @names;
        $collection_items{$dir} = \@sorted_items;
    }
    if (@collections) {
        $manifest{COLLECTIONS}       = \%collections;
        $manifest{COLLECTION_ITEMS}  = \%collection_items;
        $manifest{COLLECTION_TITLES} = \%collection_titles;
    }

    # Pre-scan template directory to build a layout lookup table
    my %template_map;
    find(
        sub {
            return unless -f $_;
            if ( $_ =~ /^(.+)\.(tmpl|template|html|tt2?)$/ ) {
                $template_map{$1} = $_;
            }
        },
        $manifest{TT_DIR}
    );
    $manifest{TEMPLATE_MAP} = \%template_map;
    $manifest{BUILT_PAGES}  = [];
    $manifest{ABS_SRC}      = abs_path( $manifest{SRC} );
    make_path( $manifest{DEST} ) unless -d $manifest{DEST};
    $manifest{ABS_DEST}     = abs_path( $manifest{DEST} );

    # the actual build (writes rendered HTML directly into DEST, never modifying SRC)
    find(
        {
            wanted => sub { build(%manifest) }
        },
        $manifest{SRC}
    );

    # rsync static assets from SRC to DEST
    open my $exclude_fh, ">", "exclude.txt";
    my @excludes = split /,/, $manifest{EXCLUDE};
    for my $line (@excludes) {
        say $exclude_fh "$line";
    }
    close $exclude_fh;

    my $info_flags = "NONE";
    $info_flags = "ALL" if $opts{verbose};

    my $rsync_exit = system "rsync", "-avmh", "--exclude-from=exclude.txt",
      "--info=$info_flags", "$manifest{SRC}/",
      $manifest{DEST};
    unlink("exclude.txt");
    if ( $rsync_exit != 0 ) {
        die "bss: rsync failed with exit status " . ( $rsync_exit >> 8 ) . "\n";
    }

    # Generate robots.txt, sitemap.xml, and feed.xml
    write_seo_files(%manifest);

    # Gather stats and write build metadata
    my $elapsed_ms = int( ( time() - $start_time ) * 1000 );
    $build_id++;
    my ( $page_count, $file_count, $total_size ) =
      gather_site_stats( $manifest{DEST} );

    write_bss_meta(
        $manifest{DEST},
        {
            build_id         => $build_id,
            build_time       => strftime( "%Y-%m-%d %H:%M:%S", localtime() ),
            build_duration_ms => $elapsed_ms,
            page_count       => $page_count,
            file_count       => $file_count,
            total_size_bytes => $total_size,
        }
    );
}

sub gather_site_stats {
    my ($dest_dir) = @_;
    my ( $page_count, $file_count, $total_size ) = ( 0, 0, 0 );
    find(
        sub {
            return unless -f $_;
            return if $_ eq '__bss_meta.json';
            $file_count++;
            $total_size += -s $_;
            $page_count++ if /\.html$/;
        },
        $dest_dir
    );
    return ( $page_count, $file_count, $total_size );
}

sub write_bss_meta {
    my ( $dest, $stats ) = @_;
    my $meta_path = catfile( $dest, '__bss_meta.json' );
    open my $fh, ">", $meta_path;
    printf $fh "{\n";
    printf $fh "  \"build_id\": %d,\n",           $stats->{build_id};
    printf $fh "  \"build_time\": \"%s\",\n",      $stats->{build_time};
    printf $fh "  \"build_duration_ms\": %d,\n",   $stats->{build_duration_ms};
    printf $fh "  \"page_count\": %d,\n",           $stats->{page_count};
    printf $fh "  \"file_count\": %d,\n",           $stats->{file_count};
    printf $fh "  \"total_size_bytes\": %d\n",      $stats->{total_size_bytes};
    printf $fh "}\n";
    close $fh;
}

sub scan_src_mtimes {
    my ( $src_dir, $tt_dir ) = @_;
    my %mtimes;
    find(
        sub {
            return unless -f $_;
            return if /\.html$/;    # skip generated HTML
            return if $_ =~ $EDITOR_JUNK_RE;
            $mtimes{$File::Find::name} = ( stat($_) )[9];
        },
        $src_dir
    );
    if ( defined $tt_dir && -d $tt_dir ) {
        find(
            sub {
                return unless -f $_;
                return if $_ =~ $EDITOR_JUNK_RE;
                $mtimes{$File::Find::name} = ( stat($_) )[9];
            },
            $tt_dir
        );
    }
    return %mtimes;
}

sub has_changes {
    my ( $old_ref, $new_ref ) = @_;
    for my $file ( keys %$new_ref ) {
        return 1 unless exists $old_ref->{$file};
        return 1 if $new_ref->{$file} != $old_ref->{$file};
    }
    for my $file ( keys %$old_ref ) {
        return 1 unless exists $new_ref->{$file};
    }
    return 0;
}

sub fork_watcher {
    my %manifest = @_;

    defined( my $pid = fork() ) or die "Can't fork watcher: $!";

    if ( $pid == 0 ) {
        # Child process: watch for file changes and rebuild.
        # Create a new session so the child is fully detached from the
        # parent's controlling terminal, then redirect stdout/stderr to
        # /dev/null so rebuild output (including rsync) never leaks to
        # the parent terminal or other terminal windows.
        setsid();
        open STDOUT, '>', '/dev/null' or die "Can't redirect STDOUT: $!";
        open STDERR, '>', '/dev/null' or die "Can't redirect STDERR: $!";

        my %last_mtimes =
          scan_src_mtimes( $manifest{SRC}, $manifest{TT_DIR} );

        while ( !$quit ) {
            sleep 1;
            my %current =
              scan_src_mtimes( $manifest{SRC}, $manifest{TT_DIR} );
            if ( has_changes( \%last_mtimes, \%current ) ) {
                eval { run_build(%manifest) };
                %last_mtimes =
                  scan_src_mtimes( $manifest{SRC}, $manifest{TT_DIR} );
            }
        }
        exit 0;
    }
}

sub build {
    my %manifest   = @_;
    my $filename = $_;
    if ( -d $filename ) {
        my $resolved = abs_path($File::Find::name);
        if ( defined $resolved && $resolved eq $manifest{TT_DIR} ) {
            say "Ignoring: $File::Find::name" if $opts{verbose};
            $File::Find::prune = 1;
        }
    }
    elsif ( $_ =~ /$MD_EXT_RE/ ) {
        handle_yaml(%manifest);
    }
    elsif ( $_ =~ /\.(png|jpe?g|gif|svg)$/i ) {
        # images are copied as-is by rsync
    }
}

sub handle_yaml {
    my %manifest = @_;
    my $yaml;
    my $markdown = $_;
    open(my $MD, $markdown);

    local $/;
    my $data = <$MD>;
    close $MD;

    my $body = $data;
    if ( $data =~ /\A---(.+?)---\s*/s ) {
        $yaml = Load($1);
        $body = substr($data, $+[0]);
    }
    $yaml //= {};
    write_html( $markdown, $yaml, $body, %manifest );
}

sub extract_description {
    my ($html) = @_;
    return '' unless defined $html;
    my $text = $html;
    $text =~ s{<(script|style|svg)\b[^>]*>.*?</\1>}{ }gis;
    $text =~ s{<[^>]+>}{ }gs;
    $text =~ s{&amp;}{&}gi;
    $text =~ s{&lt;}{<}gi;
    $text =~ s{&gt;}{>}gi;
    $text =~ s{&quot;}{"}gi;
    $text =~ s{&#39;|&apos;}{'}gi;
    $text =~ s{\s+}{ }gs;
    $text =~ s/^\s+|\s+$//g;
    if ( length($text) > 160 ) {
        $text = substr( $text, 0, 157 );
        $text =~ s/\s+\S*$//;
        $text .= '...';
    }
    return $text;
}

sub xml_escape {
    my ($s) = @_;
    return '' unless defined $s;
    $s =~ s/&/&amp;/g;
    $s =~ s/</&lt;/g;
    $s =~ s/>/&gt;/g;
    $s =~ s/"/&quot;/g;
    $s =~ s/'/&apos;/g;
    return $s;
}

sub write_seo_files {
    my %manifest = @_;
    my $dest     = $manifest{DEST};
    my $base_url = $manifest{BASE_URL} // '';

    # 1. robots.txt (unless user provided one in SRC)
    my $src_robots = catfile( $manifest{SRC}, 'robots.txt' );
    unless ( -e $src_robots ) {
        open my $rfh, ">", catfile( $dest, 'robots.txt' );
        say $rfh "User-agent: *";
        say $rfh "Allow: /";
        say $rfh "Sitemap: $base_url/sitemap.xml" if $base_url;
        close $rfh;
    }

    return unless $base_url;

    my @pages = @{ $manifest{BUILT_PAGES} // [] };

    # 2. sitemap.xml
    open my $sfh, ">", catfile( $dest, 'sitemap.xml' );
    say $sfh '<?xml version="1.0" encoding="UTF-8"?>';
    say $sfh '<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">';
    my @sorted_pages = sort { $a->{rel_url} cmp $b->{rel_url} } @pages;
    for my $p (@sorted_pages) {
        my $loc = xml_escape( $p->{canonical_url} );
        say $sfh "  <url>";
        say $sfh "    <loc>$loc</loc>";
        say $sfh "    <lastmod>$p->{date}</lastmod>" if $p->{date};
        say $sfh "  </url>";
    }
    say $sfh '</urlset>';
    close $sfh;

    # 3. feed.xml (RSS 2.0 for posts, newest first)
    my @posts =
      sort { ( $b->{date} // '' ) cmp( $a->{date} // '' ) || $b->{rel_url} cmp $a->{rel_url} }
      grep { ( $_->{layout} // '' ) eq 'post' || $_->{rel_url} =~ m{^/posts/} }
      @pages;

    my $site_title = xml_escape( $manifest{SITE_TITLE} || $base_url );
    my $site_desc  = xml_escape( $manifest{SITE_DESC}  || $site_title );
    my $site_link  = xml_escape("$base_url/");

    open my $ffh, ">", catfile( $dest, 'feed.xml' );
    say $ffh '<?xml version="1.0" encoding="UTF-8"?>';
    say $ffh '<rss version="2.0" xmlns:atom="http://www.w3.org/2005/Atom">';
    say $ffh '  <channel>';
    say $ffh "    <title>$site_title</title>";
    say $ffh "    <link>$site_link</link>";
    say $ffh "    <description>$site_desc</description>";
    say $ffh '    <atom:link href="' . xml_escape("$base_url/feed.xml") . '" rel="self" type="application/rss+xml" />';
    for my $p (@posts) {
        my $ptitle = xml_escape( $p->{title} || $p->{rel_url} );
        my $plink  = xml_escape( $p->{canonical_url} );
        my $pdesc  = xml_escape( $p->{description} // '' );
        say $ffh "    <item>";
        say $ffh "      <title>$ptitle</title>";
        say $ffh "      <link>$plink</link>";
        say $ffh "      <guid>$plink</guid>";
        say $ffh "      <description>$pdesc</description>" if length $pdesc;
        if ( ( $p->{date} // '' ) =~ /^(\d{4})-(\d{2})-(\d{2})$/ ) {
            my @months = qw(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec);
            my $m = $months[ $2 - 1 ] // 'Jan';
            say $ffh "      <pubDate>$3 $m $1 00:00:00 +0000</pubDate>";
        }
        say $ffh "    </item>";
    }
    say $ffh '  </channel>';
    say $ffh '</rss>';
    close $ffh;
}

sub write_html {
    my ( $html, $yaml, $body, %manifest ) = @_;
    $html =~ s/$MD_EXT_RE/\.html/;

    my $template = Template->new( $manifest{TT_CONFIG} );

    my $rendered_body = markdown($body);

    # Compute relative & canonical URLs
    my $abs_src  = $manifest{ABS_SRC};
    my $abs_dir  = abs_path('.');
    my $rel_dir  = File::Spec->abs2rel( $abs_dir, $abs_src );
    my $rel_path = ( $rel_dir eq '.' || $rel_dir eq '' ) ? $html : "$rel_dir/$html";
    $rel_path =~ s{\\}{/}g;
    my $rel_url = "/$rel_path";
    $rel_url = "/" if $rel_url eq "/index.html";
    my $canonical_url = $manifest{BASE_URL} ? "$manifest{BASE_URL}$rel_url" : '';

    # Extract description from frontmatter or rendered body
    my $description = $yaml->{description} // '';
    $description = extract_description($rendered_body) unless length $description;
    $description = $manifest{SITE_DESC} // '' unless length $description;

    # Extract date from YAML or YYYY-MM-DD filename prefix
    my $date = $yaml->{date} // '';
    if ( !$date && $html =~ /^(\d{4}-\d{2}-\d{2})-/ ) {
        $date = $1;
    }

    my $layout_name = $yaml->{layout} // '';

    my $dest_dir = ( $rel_dir eq '.' || $rel_dir eq '' )
      ? $manifest{ABS_DEST}
      : File::Spec->catdir( $manifest{ABS_DEST}, $rel_dir );
    make_path($dest_dir) unless -d $dest_dir;
    my $out_path = File::Spec->catfile( $dest_dir, $html );
    open my $HTML, ">", $out_path or die "bss: cannot write $out_path: $!\n";

    my $vars = {
        title         => $yaml->{title} // '',
        description   => $description,
        canonical_url => $canonical_url,
        rel_url       => $rel_url,
        base_url      => $manifest{BASE_URL} // '',
        site_title    => $manifest{SITE_TITLE} // '',
        layout        => $layout_name,
        date              => $date,
        body              => [$rendered_body],
        collections       => $manifest{COLLECTIONS},
        collection_items  => $manifest{COLLECTION_ITEMS},
        collection_titles => $manifest{COLLECTION_TITLES},
    };

    # Resolve layout name to a template file via the pre-scanned map
    my $layout_file = $manifest{TEMPLATE_MAP}->{$layout_name};
    unless ( defined $layout_file ) {
        warn "No template found for layout '$layout_name' in $html\n";
        close $HTML;
        return;
    }

    $template->process( $layout_file, $vars, $HTML )
      or die $template->error();
    close $HTML;

    push @{ $manifest{BUILT_PAGES} }, {
        rel_url       => $rel_url,
        canonical_url => $canonical_url,
        title         => $yaml->{title} // '',
        description   => $description,
        date          => $date,
        layout        => $layout_name,
    };

    my $title = $yaml->{title} // $html;
    say "$title processed." if $opts{verbose};
}

sub server {
    my %manifest = @_;

    my $listen_socket = IO::Socket::INET->new(
        LocalPort => $manifest{PORT},
        Listen    => "SOMAXCONN",
        Reuse     => 1
    ) or die "Can't create listen socket: $!";
    say "Started local dev server on $manifest{PORT}!";

    while ( !$quit ) {

        next unless my $connection = $listen_socket->accept;

        defined( my $child = fork() ) or die "Can't fork: $!";

        if ( $child == 0 ) {
            $listen_socket->close;
            handle_connection($connection);
            exit 0;
        }
        $connection->close;
    }
}
=head1 NAME

boring static site generator

=head1 SYNOPSIS

bss build [options]

     Options:
       -h, --help     display this help message
       -s, --server   serves manifest DEST
       -v, --verbose  gets talkative

=head1 DESCRIPTION

bss is a boring static site generator.
There isn't much to it. As such, beware!

=head1 LICENSE

This is released under the Artistic
License. See L<perlartistic>.
=cut
