#!/bin/bash

# Paymenter Auto-Restore & Installer Script
# Created for rixzgame.web.id

# Text Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[0;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

clear
echo -e "${BLUE}======================================================${NC}"
echo -e "${BLUE}        PAYMENTER AUTO-RESTORE & INSTALLER            ${NC}"
echo -e "${BLUE}======================================================${NC}"
echo ""

# 1. Root Check
if [ "$EUID" -ne 0 ]; then
  echo -e "${RED}Error: Please run this script as root or using sudo!${NC}"
  exit 1
fi

# Detect OS
if [ -f /etc/debian_version ]; then
    OS_FAMILY="debian"
else
    OS_FAMILY="unknown"
fi

install_package() {
    local pkg=$1
    echo -e "${YELLOW}Installing missing package: $pkg...${NC}"
    if [ "$OS_FAMILY" == "debian" ]; then
        apt-get update -y &>/dev/null
        apt-get install -y "$pkg"
    else
        echo -e "${RED}Please install '$pkg' manually on your OS.${NC}"
    fi
}

# 2. Check and Install System Dependencies
echo -e "${YELLOW}[1/7] Checking system dependencies...${NC}"

# Check unzip
if ! command -v unzip &> /dev/null; then
    install_package "unzip"
fi

# Check mysql client
if ! command -v mysql &> /dev/null; then
    install_package "mariadb-client"
fi

# Check curl
if ! command -v curl &> /dev/null; then
    install_package "curl"
fi

# Check PHP
if ! command -v php &> /dev/null; then
    echo -e "${YELLOW}PHP is not installed. Installing PHP 8.3 and extensions...${NC}"
    if [ "$OS_FAMILY" == "debian" ]; then
        apt-get update -y
        apt-get install -y software-properties-common ca-certificates lsb-release apt-transport-https
        # Add PHP repository
        if grep -q "Ubuntu" /etc/issue 2>/dev/null || grep -q "Ubuntu" /etc/os-release 2>/dev/null; then
            add-apt-repository -y ppa:ondrej/php
        else
            # Debian
            curl -sSLo /usr/share/keyrings/deb.sury.org-php.gpg https://packages.sury.org/php/apt.gpg
            echo "deb [signed-by=/usr/share/keyrings/deb.sury.org-php.gpg] https://packages.sury.org/php/ $(lsb_release -sc) main" > /etc/apt/sources.list.d/php.list
        fi
        apt-get update -y
        apt-get install -y php8.3-cli php8.3-common php8.3-mysql php8.3-xml php8.3-curl php8.3-gd php8.3-mbstring php8.3-zip php8.3-bcmath php8.3-intl php8.3-opcache php8.3-fpm
    else
        echo -e "${RED}PHP is missing. Please install PHP 8.2 or 8.3 and its extensions manually.${NC}"
        exit 1
    fi
fi

# If PHP is installed, verify extensions
PHP_VER=$(php -r "echo PHP_MAJOR_VERSION.'.'.PHP_MINOR_VERSION;")
echo -e "${GREEN}PHP Version $PHP_VER detected.${NC}"

EXTENSIONS=("mysql" "xml" "curl" "gd" "mbstring" "zip" "bcmath" "intl")
MISSING_EXTS=()

for ext in "${EXTENSIONS[@]}"; do
    if ! php -m | grep -qi "^$ext$"; then
        # Handle special cases where module name is different in php -m vs package name
        if [ "$ext" == "mysql" ] && php -m | grep -qiE "pdo_mysql|mysqli"; then
            continue
        fi
        if [ "$ext" == "xml" ] && php -m | grep -qiE "dom|simplexml|xmlwriter"; then
            continue
        fi
        MISSING_EXTS+=("$ext")
    fi
done

if [ ${#MISSING_EXTS[@]} -gt 0 ]; then
    echo -e "${YELLOW}Missing PHP extensions: ${MISSING_EXTS[*]}. Attempting auto-installation...${NC}"
    if [ "$OS_FAMILY" == "debian" ]; then
        apt-get update -y &>/dev/null
        for ext in "${MISSING_EXTS[@]}"; do
            pkg_name="php${PHP_VER}-${ext}"
            if [ "$ext" == "mysql" ]; then
                pkg_name="php${PHP_VER}-mysql"
            fi
            apt-get install -y "$pkg_name"
        done
        # Restart php-fpm if active
        if systemctl is-active --quiet "php${PHP_VER}-fpm"; then
            systemctl restart "php${PHP_VER}-fpm"
        fi
    else
        echo -e "${RED}Please install missing extensions manually: ${MISSING_EXTS[*]}${NC}"
    fi
fi

echo -e "${GREEN}Dependencies and PHP extensions OK!${NC}"
echo ""

# 3. Select Backup File
echo -e "${YELLOW}[2/7] Selecting backup file...${NC}"
BACKUP_DIR="/var/www/paymenter/storage/app/backups"
BACKUP_FILE=""

# If backup directory exists, list files
if [ -d "$BACKUP_DIR" ]; then
  files=($(ls $BACKUP_DIR/*.zip 2>/dev/null))
  if [ ${#files[@]} -gt 0 ]; then
    echo -e "Available backups in $BACKUP_DIR:"
    for i in "${!files[@]}"; do
      filename=$(basename "${files[$i]}")
      echo -e "  [$i] $filename"
    done
    
    echo -ne "Select backup index [0-$(( ${#files[@]} - 1 ))] or enter absolute path: "
    read -r selection
    
    if [[ "$selection" =~ ^[0-9]+$ ]] && [ "$selection" -lt "${#files[@]}" ]; then
      BACKUP_FILE="${files[$selection]}"
    else
      BACKUP_FILE="$selection"
    fi
  fi
fi

# If no file selected yet, prompt for manual path
if [ -z "$BACKUP_FILE" ]; then
  echo -ne "Enter the absolute path to your backup ZIP file: "
  read -r BACKUP_FILE
fi

# Verify backup file exists
if [ ! -f "$BACKUP_FILE" ]; then
  echo -e "${RED}Error: Backup file '$BACKUP_FILE' not found!${NC}"
  exit 1
fi
echo -e "${GREEN}Selected backup: $BACKUP_FILE${NC}"
echo ""

# 4. Target Directory Setup
echo -e "${YELLOW}[3/7] Configuring target directory...${NC}"
echo -ne "Enter target installation directory [default: /var/www/paymenter]: "
read -r TARGET_DIR
if [ -z "$TARGET_DIR" ]; then
  TARGET_DIR="/var/www/paymenter"
fi

# Create target dir if it doesn't exist
if [ ! -d "$TARGET_DIR" ]; then
  echo -e "Creating directory $TARGET_DIR..."
  mkdir -p "$TARGET_DIR"
fi

# Warning if target directory is not empty
if [ "$(ls -A $TARGET_DIR)" ]; then
  echo -e "${RED}WARNING: Target directory '$TARGET_DIR' is not empty!${NC}"
  echo -ne "Do you want to backup current files to target_backup/ and continue? (y/n): "
  read -r overwrite
  if [ "$overwrite" != "y" ]; then
    echo -e "${RED}Restoration cancelled by user.${NC}"
    exit 1
  fi
  
  BACKUP_OLD_DIR="${TARGET_DIR}_backup_$(date +%s)"
  echo -e "Backing up old files to $BACKUP_OLD_DIR..."
  mv "$TARGET_DIR" "$BACKUP_OLD_DIR"
  mkdir -p "$TARGET_DIR"
fi
echo ""

# 5. Extract Files
echo -e "${YELLOW}[4/7] Extracting backup files...${NC}"
unzip -q "$BACKUP_FILE" -d "$TARGET_DIR"
if [ $? -ne 0 ]; then
  echo -e "${RED}Error: Extraction failed!${NC}"
  exit 1
fi
echo -e "${GREEN}Files extracted successfully to $TARGET_DIR!${NC}"
echo ""

# 6. Database Restore
echo -e "${YELLOW}[5/7] Restoring Database...${NC}"
ENV_PATH="$TARGET_DIR/.env"
SQL_DUMP_PATH="$TARGET_DIR/database_backup.sql"

if [ -f "$ENV_PATH" ] && [ -f "$SQL_DUMP_PATH" ]; then
  # Load env variables
  DB_HOST=$(grep -E "^DB_HOST=" "$ENV_PATH" | cut -d'=' -f2 | tr -d '\r')
  DB_PORT=$(grep -E "^DB_PORT=" "$ENV_PATH" | cut -d'=' -f2 | tr -d '\r')
  DB_DATABASE=$(grep -E "^DB_DATABASE=" "$ENV_PATH" | cut -d'=' -f2 | tr -d '\r')
  DB_USERNAME=$(grep -E "^DB_USERNAME=" "$ENV_PATH" | cut -d'=' -f2 | tr -d '\r')
  DB_PASSWORD=$(grep -E "^DB_PASSWORD=" "$ENV_PATH" | cut -d'=' -f2 | tr -d '\r')

  echo -e "Database config loaded from .env:"
  echo -e "  Host: $DB_HOST"
  echo -e "  Port: $DB_PORT"
  echo -e "  Database: $DB_DATABASE"
  echo -e "  User: $DB_USERNAME"
  echo ""

  echo -ne "Do you want to import the SQL dump into '$DB_DATABASE'? (y/n): "
  read -r import_db
  if [ "$import_db" == "y" ]; then
    # Test connection and create database if not exists
    mysql -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USERNAME" -p"$DB_PASSWORD" -e "CREATE DATABASE IF NOT EXISTS \`$DB_DATABASE\`;" 2>/dev/null
    
    if [ $? -eq 0 ]; then
      echo -e "Importing database dump..."
      mysql -h "$DB_HOST" -P "$DB_PORT" -u "$DB_USERNAME" -p"$DB_PASSWORD" "$DB_DATABASE" < "$SQL_DUMP_PATH"
      if [ $? -eq 0 ]; then
        echo -e "${GREEN}Database imported successfully!${NC}"
      else
        echo -e "${RED}Error: Failed to import SQL file.${NC}"
      fi
    else
      echo -e "${RED}Error: Cannot connect to MySQL using .env credentials.${NC}"
      echo -e "Please verify your MySQL server is running and username/password are correct."
    fi
  else
    echo -e "${YELLOW}Database import skipped.${NC}"
  fi
  
  # Remove SQL dump from target directory for security
  rm -f "$SQL_DUMP_PATH"
else
  echo -e "${RED}Warning: .env or database_backup.sql not found in backup. Skipping database restore.${NC}"
fi
echo ""

# 7. Web Server Configuration
echo -e "${YELLOW}[6/7] Web Server Configuration...${NC}"
echo -ne "Do you want to auto-configure Nginx server block for this installation? (y/n): "
read -r configure_nginx

if [ "$configure_nginx" == "y" ]; then
  if ! command -v nginx &> /dev/null; then
    echo -e "Nginx is not installed. Installing Nginx..."
    install_package "nginx"
  fi

  echo -ne "Enter your Domain name (e.g. rixzgame.web.id): "
  read -r DOMAIN
  if [ -z "$DOMAIN" ]; then
    echo -e "${RED}Invalid domain. Nginx configuration skipped.${NC}"
  else
    NGINX_CONF="/etc/nginx/sites-available/paymenter"
    
    # Write Nginx configuration block
    cat <<EOF > "$NGINX_CONF"
server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;
    root $TARGET_DIR/public;

    add_header X-Frame-Options "SAMEORIGIN";
    add_header X-Content-Type-Options "nosniff";

    index index.php;

    charset utf-8;

    location / {
        try_files \$uri \$uri/ /index.php?\$query_string;
    }

    location = /favicon.ico { access_log off; log_not_found off; }
    location = /robots.txt  { access_log off; log_not_found off; }

    error_page 404 /index.php;

    location ~ \.php\$ {
        fastcgi_pass unix:/var/run/php/php${PHP_VER}-fpm.sock;
        fastcgi_param SCRIPT_FILENAME \$realpath_root\$fastcgi_script_name;
        include fastcgi_params;
    }

    location ~ /\.ht {
        deny all;
    }
}
EOF
    
    # Enable site
    ln -sf "$NGINX_CONF" "/etc/nginx/sites-enabled/"
    rm -f /etc/nginx/sites-enabled/default
    
    # Test and reload Nginx
    nginx -t &>/dev/null
    if [ $? -eq 0 ]; then
      systemctl restart nginx
      echo -e "${GREEN}Nginx configured and restarted successfully for $DOMAIN!${NC}"
      echo -e "${YELLOW}TIP: You can configure SSL using certbot: apt install certbot python3-certbot-nginx -y && certbot --nginx -d $DOMAIN${NC}"
    else
      echo -e "${RED}Error: Nginx config test failed. Please check $NGINX_CONF manualy.${NC}"
    fi
  fi
fi
echo ""

# 8. Set Permissions and Finalize
echo -e "${YELLOW}[7/7] Setting permissions and optimizing...${NC}"

# Find web server user (usually www-data)
WEB_USER="www-data"
if id "nginx" &>/dev/null; then
  WEB_USER="nginx"
fi

echo -e "Setting ownership to $WEB_USER:$WEB_USER..."
chown -R $WEB_USER:$WEB_USER "$TARGET_DIR"
find "$TARGET_DIR" -type d -exec chmod 755 {} \;
find "$TARGET_DIR" -type f -exec chmod 644 {} \;

# Storage permissions
if [ -d "$TARGET_DIR/storage" ]; then
  chmod -R 775 "$TARGET_DIR/storage"
  chmod -R 775 "$TARGET_DIR/bootstrap/cache"
fi

# Run artisan commands
echo -e "Running Laravel cleanup and optimization..."
cd "$TARGET_DIR" || exit

# Re-link storage
if [ -d "public/storage" ]; then
  rm -f public/storage
fi
php artisan storage:link --quiet

# Clear and optimize
php artisan optimize:clear --quiet
php artisan migrate --force

echo ""
echo -e "${GREEN}======================================================${NC}"
echo -e "${GREEN}        PAYMENTER RESTORE COMPLETED SUCCESSFULLY!      ${NC}"
echo -e "${GREEN}======================================================${NC}"
echo -e "Your website has been restored at: ${BLUE}$TARGET_DIR${NC}"
echo -e "Please check if your domain configuration points to: ${BLUE}$TARGET_DIR/public${NC}"
echo -e "${GREEN}======================================================${NC}"
echo ""
