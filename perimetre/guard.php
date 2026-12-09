<?php
#ddev-generated
// Perimetre local guard. Loaded before every PHP request in DDEV by .ddev/php/perimetre.ini,
// so a pulled copy of a site can't act on the outside world. (Missing uploads: see media.sh.)

(function () {
	$config = [];
	$file   = '/var/www/html/.ddev/perimetre.yaml';
	if ( is_readable( $file ) && function_exists( 'yaml_parse_file' ) ) {
		$parsed = @yaml_parse_file( $file );
		if ( is_array( $parsed ) ) {
			$config = $parsed;
		}
	}

	// Outgoing HTTP from WordPress is blocked, except WordPress.org (updates) and the site's allowlist.
	$allowed = array_merge( [ '*.wordpress.org' ], array_map( 'strval', (array) ( $config['allowed_hosts'] ?? [] ) ) );
	if ( ! defined( 'WP_HTTP_BLOCK_EXTERNAL' ) ) {
		define( 'WP_HTTP_BLOCK_EXTERNAL', true );
	}
	if ( ! defined( 'WP_ACCESSIBLE_HOSTS' ) ) {
		define( 'WP_ACCESSIBLE_HOSTS', implode( ',', $allowed ) );
	}
})();
